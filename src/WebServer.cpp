#include "WebServer.h"

#include "SimHostScreen.h"
#include "SimulatorNetworkPorts.h"
#include "SimulatorRebootResets.h"
#include <Logging.h>
#include <arpa/inet.h>
#include <chrono>
#include <condition_variable>
#include <fcntl.h>
#include <mutex>
#include <netinet/in.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <unistd.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cerrno>
#include <cstdlib>
#include <cstring>
#include <map>
#include <sstream>
#include <string_view>
#include <thread>
#include <utility>
#include <vector>

namespace {
// The most a BUFFERED request body may be (a multipart POST, a JSON POST).
// The 413 text below names this figure; change them together.
constexpr size_t MAX_BODY_SIZE = 256UL * 1024UL * 1024UL;
constexpr size_t UPLOAD_CHUNK_SIZE = 4096;

std::string lower(std::string value) {
  std::transform(
      value.begin(), value.end(), value.begin(),
      [](unsigned char c) { return static_cast<char>(std::tolower(c)); });
  return value;
}

std::string trim(std::string value) {
  while (!value.empty() &&
         std::isspace(static_cast<unsigned char>(value.front())))
    value.erase(value.begin());
  while (!value.empty() &&
         std::isspace(static_cast<unsigned char>(value.back())))
    value.pop_back();
  return value;
}

// A port of the device's own decoder, arduino-esp32 3.3.7
// WebServer::urlDecode (libraries/WebServer/src/Parsing.cpp:591), kept the
// same byte for byte so a name lands on the host card as it lands on the
// device's: '+' is a space, '%' takes the next two characters whatever they
// are and runs them through strtol (so "%zz" is a NUL byte and "%4z" is
// 0x04), and a '%' with fewer than two characters after it stays a '%'.
// The device's parser calls this once on each query and form argument. It is
// never applied to the request path that is handed on (see the request-line
// parse in begin()): the firmware's WebDAV handler decodes that once itself,
// with its own path rule, where '+' stays a '+' (firmware
// src/network/DavPathDecode.h).
std::string urlDecodeStd(const std::string &input) {
  std::string out;
  out.reserve(input.size());
  const size_t len = input.size();
  size_t i = 0;
  while (i < len) {
    const char encoded = input[i++];
    if (encoded == '%' && i + 1 < len) {
      char hex[] = "0x00";
      hex[2] = input[i++];
      hex[3] = input[i++];
      out.push_back(static_cast<char>(std::strtol(hex, nullptr, 16)));
    } else {
      out.push_back(encoded == '+' ? ' ' : encoded);
    }
  }
  return out;
}

const char *reasonForStatus(int status) {
  switch (status) {
  case 200:
    return "OK";
  case 201:
    return "Created";
  case 204:
    return "No Content";
  case 207:
    return "Multi-Status";
  case 400:
    return "Bad Request";
  case 403:
    return "Forbidden";
  case 404:
    return "Not Found";
  case 405:
    return "Method Not Allowed";
  case 409:
    return "Conflict";
  case 411:
    return "Length Required";
  case 412:
    return "Precondition Failed";
  case 413:
    return "Payload Too Large";
  case 415:
    return "Unsupported Media Type";
  case 500:
    return "Internal Server Error";
  case 501:
    return "Not Implemented";
  default:
    return "OK";
  }
}

HTTPMethod methodFromString(const std::string &method) {
  if (method == "GET")
    return HTTP_GET;
  if (method == "POST")
    return HTTP_POST;
  if (method == "PUT")
    return HTTP_PUT;
  if (method == "PATCH")
    return HTTP_PATCH;
  if (method == "DELETE")
    return HTTP_DELETE;
  if (method == "OPTIONS")
    return HTTP_OPTIONS;
  if (method == "PROPFIND")
    return HTTP_PROPFIND;
  if (method == "HEAD")
    return HTTP_HEAD;
  if (method == "MKCOL")
    return HTTP_MKCOL;
  if (method == "MOVE")
    return HTTP_MOVE;
  if (method == "COPY")
    return HTTP_COPY;
  if (method == "LOCK")
    return HTTP_LOCK;
  if (method == "UNLOCK")
    return HTTP_UNLOCK;
  return HTTP_ANY;
}

void parseArgs(const std::string &encoded,
               std::vector<std::pair<String, String>> &args) {
  size_t start = 0;
  while (start <= encoded.size()) {
    const size_t amp = encoded.find('&', start);
    const std::string item = encoded.substr(
        start, amp == std::string::npos ? std::string::npos : amp - start);
    if (!item.empty()) {
      const size_t eq = item.find('=');
      if (eq == std::string::npos) {
        args.emplace_back(String(urlDecodeStd(item)), String(""));
      } else {
        args.emplace_back(String(urlDecodeStd(item.substr(0, eq))),
                          String(urlDecodeStd(item.substr(eq + 1))));
      }
    }
    if (amp == std::string::npos)
      break;
    start = amp + 1;
  }
}

bool sendAll(int client, const void *data, size_t len) {
  const auto *ptr = static_cast<const char *>(data);
#ifdef MSG_NOSIGNAL
  constexpr int sendFlags = MSG_NOSIGNAL;
#else
  constexpr int sendFlags = 0;
#endif
  while (len > 0) {
    const ssize_t written = ::send(client, ptr, len, sendFlags);
    if (written < 0 && errno == EINTR)
      continue;
    if (written <= 0)
      return false;
    ptr += written;
    len -= static_cast<size_t>(written);
  }
  return true;
}

void sendSimpleResponse(int client, int code, const char *message) {
  const char *body = message ? message : "";
  std::ostringstream out;
  out << "HTTP/1.1 " << code << " " << reasonForStatus(code) << "\r\n"
      << "Content-Length: " << strlen(body) << "\r\n"
      << "Content-Type: text/plain\r\n"
      << "Connection: close\r\n\r\n"
      << body;
  sendAll(client, out.str().data(), out.str().size());
}

// Socket timeouts, by phase. The request line and headers arrive in one
// burst from a peer that just connected, and every second spent waiting for
// them is a second the single accept worker cannot serve anyone else
// (network hunt 2026-09-04, finding 8) -- so that phase stays short. A body
// and a response are transfers: a browser feeding a multipart POST can
// pause while it reads the next slice of a file it does not hold locally, and
// a peer draining a 40 MB download can stall while its own disk catches up.
// One 5 s timeout across both phases cut such transfers off mid-stream,
// which reached the owner as "downloads and uploads fail with partial data
// transfers" (2026-09-06). The response side matters as much as the body
// side: the firmware streams a download through client.write() on this same
// socket, and SO_SNDTIMEO governs that too.
//
// 1 s per read and 2 s in all for the header phase (owner 2026-10-07, S-036's
// remaining half, "shorter header timeout" over an accept pool). SO_RCVTIMEO
// re-arms on every byte, so a peer dripping one byte every half second held
// the worker for as long as it liked under any per-read value; the deadline is
// what caps it. An idle connection now costs the next client ~1 s, not ~5 s.
constexpr int HEADER_TIMEOUT_S = 1;
constexpr int HEADER_DEADLINE_MS = 2000;
constexpr int TRANSFER_TIMEOUT_S = 60;

void setSocketTimeouts(int client, int seconds) {
  timeval timeout{};
  timeout.tv_sec = seconds;
  setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
  setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
#ifdef SO_NOSIGPIPE
  int yes = 1;
  setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
#endif
}

struct MultipartPart {
  std::string name;
  std::string filename;
  // The part named a filename, even an empty one: a browser form submitted with
  // no file chosen sends filename="", and the device still takes it as a file
  // part (Parsing.cpp, argIsFile). Read as a text field here, it never reached
  // the firmware's "no file was chosen" refusal (F-09).
  bool isFile = false;
  // A view INTO the request body, not a copy of it: the body is the whole
  // upload, and a second copy per part was one of the three that made a
  // curl -F upload peak at about 4.4 times its size in RAM (R-13). Valid
  // for as long as the body string it was parsed from is alive and
  // unchanged, which is the length of one dispatch.
  std::string_view data;
};

std::string headerParam(const std::string &header, const char *key) {
  const std::string needle = std::string(key) + "=\"";
  const size_t start = header.find(needle);
  if (start == std::string::npos)
    return {};
  const size_t valueStart = start + needle.size();
  const size_t valueEnd = header.find('"', valueStart);
  if (valueEnd == std::string::npos)
    return {};
  return header.substr(valueStart, valueEnd - valueStart);
}

std::vector<MultipartPart> parseMultipart(const std::string &contentType,
                                          const std::string &body) {
  std::vector<MultipartPart> parts;
  const size_t boundaryPos = contentType.find("boundary=");
  if (boundaryPos == std::string::npos)
    return parts;

  std::string boundary = contentType.substr(boundaryPos + 9);
  if (!boundary.empty() && boundary.front() == '"') {
    boundary.erase(boundary.begin());
    const size_t quote = boundary.find('"');
    if (quote != std::string::npos)
      boundary.resize(quote);
  } else {
    const size_t semicolon = boundary.find(';');
    if (semicolon != std::string::npos)
      boundary.resize(semicolon);
  }
  boundary = "--" + boundary;

  size_t partStart = body.find(boundary);
  while (partStart != std::string::npos) {
    partStart += boundary.size();
    if (partStart + 2 <= body.size() && body.compare(partStart, 2, "--") == 0)
      break;
    if (partStart + 2 <= body.size() && body.compare(partStart, 2, "\r\n") == 0)
      partStart += 2;

    const size_t headersEnd = body.find("\r\n\r\n", partStart);
    if (headersEnd == std::string::npos)
      break;
    const std::string headers = body.substr(partStart, headersEnd - partStart);
    size_t dataStart = headersEnd + 4;
    size_t next = body.find(boundary, dataStart);
    if (next == std::string::npos)
      break;
    size_t dataEnd = next;
    // The CRLF before the boundary belongs to the framing, not the data --
    // but only when there is room for it after the headers, or an empty
    // part underflowed and swallowed the next part (network hunt 2026-09-04).
    if (dataEnd >= dataStart + 2 && body.compare(dataEnd - 2, 2, "\r\n") == 0)
      dataEnd -= 2;

    MultipartPart part;
    part.name = headerParam(headers, "name");
    part.filename = headerParam(headers, "filename");
    part.isFile = headers.find("filename=") != std::string::npos;
    part.data =
        std::string_view(body).substr(dataStart, dataEnd - dataStart);
    if (!part.name.empty())
      parts.push_back(std::move(part));
    partStart = next;
  }
  return parts;
}
} // namespace

struct WebServer::Impl {
  struct Route {
    String uri;
    HTTPMethod method = HTTP_GET;
    std::function<void()> handler;
    std::function<void()> uploadHandler;
  };

  explicit Impl(int serverPort)
      : port(crosspoint_simulator::mapFirmwarePort(serverPort)) {}

  int port;
  int fd = -1;
  // The client the worker is serving, so stop() can cut a peer that keeps a
  // request alive: shutting down only the LISTENING fd left join() waiting
  // for a dripping PUT to finish -- measured 37.7 s of frozen Back on a
  // 1 byte / 2 s body, bounded only by the 256 MB cap (network hunt
  // 2026-09-04). Cleared by the worker before it closes the fd, so a reused
  // descriptor is never shut down by mistake.
  std::atomic<int> activeClient{-1};
  std::atomic<bool> active{false};
  std::thread worker;
  std::vector<Route> routes;
  std::vector<std::unique_ptr<RequestHandler>> requestHandlers;
  std::function<void()> notFoundHandler;
  std::vector<Middleware::Function> middlewares;
  std::vector<String> collectedHeaders;

  // Handler dispatch is HANDED OFF to handleClient(), which the firmware calls
  // from its own loop. The accept worker parses, parks the request here, and
  // waits; no route handler, upload handler or RequestHandler::handle() runs
  // on the worker thread. See the note above handleClient().
  //
  // ONE EXCEPTION, and it is not how the device works: RequestHandler::raw()
  // (the WebDAV PUT body, curl -T). The worker calls it itself as the bytes
  // arrive -- RAW_START, every RAW_WRITE, RAW_END or RAW_ABORTED -- so the
  // firmware opens, writes, closes and renames the file on the worker thread
  // whether or not the main loop is polling. Only the PUT's status reply
  // waits for handleClient(). On the device all of it runs inside
  // handleClient() on the loop task (R-06, 2026-11-27: with the main loop
  // stalled, a 1 MB PUT here landed whole on the card and got no reply).
  std::mutex dispatchMutex;
  std::condition_variable dispatchCv;
  bool dispatchPending = false;
  bool dispatchDone = false;
  bool dispatchAbandoned = false; // server stopping: release the worker

  int currentClient = -1;
  // Parked with the request because the dispatch runs on another thread now and
  // these were locals of the accept worker's parse.
  std::string currentContentType;
  std::string currentBody;
  // Set while a route's upload callback runs for a body that is NOT multipart
  // (see the raw calls in dispatchParkedRequest()). The device has no upload
  // object then; `missingUpload` is what upload() hands back here instead of
  // the null reference, and `missingUploadRead` keeps the report to one line
  // a request.
  bool uploadMissing = false;
  bool missingUploadRead = false;
  HTTPUpload missingUpload{};
  HTTPMethod currentMethod = HTTP_GET;
  String currentUri = "/";
  std::vector<std::pair<String, String>> currentArgs;
  std::vector<std::pair<String, String>> currentHeaders;
  std::vector<std::pair<String, String>> pendingHeaders;
  size_t requestContentLength = 0;
  size_t responseContentLength = 0;
  bool responseContentLengthSet = false;
  bool responseContentLengthUnknown = false;
  bool headersSent = false;
  HTTPUpload currentUpload{};

  String argByName(const char *name) const {
    for (const auto &arg : currentArgs) {
      if (arg.first == name)
        return arg.second;
    }
    return String("");
  }

  bool hasArgName(const char *name) const {
    for (const auto &arg : currentArgs) {
      if (arg.first == name)
        return true;
    }
    return false;
  }

  // Only a header the firmware asked for with collectHeaders() can be read by
  // name, plus the two the device always keeps (WebServer::collectAllHeaders:
  // Authorization and If-None-Match). The device drops every other header of
  // a request, so firmware that reads one it never collected gets "" there;
  // answering it here would let that pass every host test.
  bool headerIsCollected(const std::string &wanted) const {
    if (wanted == "authorization" || wanted == "if-none-match")
      return true;
    for (const auto &collected : collectedHeaders) {
      if (lower(collected.s) == wanted)
        return true;
    }
    return false;
  }

  String headerByName(const char *name) const {
    const std::string wanted = lower(name ? name : "");
    if (!headerIsCollected(wanted))
      return String("");
    for (const auto &header : currentHeaders) {
      if (lower(header.first.s) == wanted)
        return header.second;
    }
    return String("");
  }

  bool hasHeaderName(const char *name) const {
    const std::string wanted = lower(name ? name : "");
    if (!headerIsCollected(wanted))
      return false;
    for (const auto &header : currentHeaders) {
      if (lower(header.first.s) == wanted)
        return true;
    }
    return false;
  }

  std::vector<RequestHandler *> rawHandlers(WebServer &server) {
    std::vector<RequestHandler *> out;
    for (auto &requestHandler : requestHandlers) {
      if (!requestHandler->canRaw(server, currentUri))
        continue;
      out.push_back(requestHandler.get());
    }
    return out;
  }

  void emitRawEvent(WebServer &server,
                    const std::vector<RequestHandler *> &handlers,
                    HTTPRawStatus status, uint8_t *buf, size_t currentSize) {
    for (auto *requestHandler : handlers) {
      HTTPRaw rawEvent{};
      rawEvent.status = status;
      rawEvent.totalSize = requestContentLength;
      rawEvent.currentSize = currentSize;
      rawEvent.buf = buf;
      requestHandler->raw(server, currentUri, rawEvent);
    }
  }

  void emitMultipartAbort() {
    for (const auto &route : routes) {
      if (!route.uploadHandler)
        continue;
      if (route.uri != currentUri)
        continue;
      if (!(route.method == currentMethod || route.method == HTTP_ANY))
        continue;
      currentUpload.status = UPLOAD_FILE_ABORTED;
      currentUpload.currentSize = 0;
      currentUpload.totalSize = requestContentLength;
      currentUpload.buf = nullptr;
      route.uploadHandler();
      break;
    }
  }

  void resetRequest() {
    currentClient = -1;
    currentMethod = HTTP_GET;
    currentUri = "/";
    currentArgs.clear();
    currentHeaders.clear();
    pendingHeaders.clear();
    requestContentLength = 0;
    responseContentLength = 0;
    responseContentLengthSet = false;
    responseContentLengthUnknown = false;
    headersSent = false;
    currentUpload = HTTPUpload{};
    // Give the body back between requests. It was kept until the next
    // request that carried one, so the app sat on a whole upload's worth
    // of memory after the upload had finished (R-13).
    std::string().swap(currentBody);
    currentContentType.clear();
  }

  void emitHeaders(int code, const char *contentType, size_t bodyLen) {
    if (headersSent || currentClient < 0)
      return;
    std::ostringstream out;
    out << "HTTP/1.1 " << code << " " << reasonForStatus(code) << "\r\n";
    if (responseContentLengthUnknown) {
      out << "Connection: close\r\n";
    } else {
      out << "Content-Length: "
          << (responseContentLengthSet ? responseContentLength : bodyLen)
          << "\r\n";
      out << "Connection: close\r\n";
    }
    out << "Content-Type: " << (contentType ? contentType : "text/plain")
        << "\r\n"
        << "Access-Control-Allow-Origin: *\r\n";
    for (const auto &header : pendingHeaders) {
      out << header.first.c_str() << ": " << header.second.c_str() << "\r\n";
    }
    out << "\r\n";
    sendAll(currentClient, out.str().data(), out.str().size());
    headersSent = true;
  }
};

namespace {

// Live servers, so the in-process reboot can shut their accept workers down.
//
// S-013: on iOS ESP.restart() is a longjmp that skips destructors, so the
// WebServer whose handler triggered the restart is never destroyed and its
// worker -- parked on the dispatch condition variable holding a client socket
// -- lives on forever. Every file transfer ends in silentRestart(), so that is
// one leaked thread and one leaked fd per transfer. Desktop never saw it: there
// the restart is execvp and the whole process is replaced.
std::mutex &liveServersLock() {
  static std::mutex m;
  return m;
}
std::vector<WebServer *> &liveServers() {
  static std::vector<WebServer *> v;
  return v;
}

const simreset::Registrar gServerReboot{[] {
  std::vector<WebServer *> snapshot;
  {
    std::lock_guard<std::mutex> lock(liveServersLock());
    snapshot = liveServers();
  }
  // stop() is idempotent and joins the worker; the handler that triggered the
  // restart runs on THIS thread (the S-003 dispatch handoff), so the worker is
  // only ever accepting or parked -- both of which stop() releases.
  for (WebServer *s : snapshot)
    s->stop();
}};

} // namespace

WebServer::WebServer(int port) : impl_(std::make_unique<Impl>(port)) {
  std::lock_guard<std::mutex> lock(liveServersLock());
  liveServers().push_back(this);
}

WebServer::~WebServer() {
  stop();
  std::lock_guard<std::mutex> lock(liveServersLock());
  auto &v = liveServers();
  v.erase(std::remove(v.begin(), v.end(), this), v.end());
}

void WebServer::begin() {
  if (impl_->active)
    return;

  impl_->fd = ::socket(AF_INET, SOCK_STREAM, 0);
  if (impl_->fd < 0) {
    LOG_ERR("WEB", "[SIM] WebServer socket failed: %s", strerror(errno));
    return;
  }

  int yes = 1;
  setsockopt(impl_->fd, SOL_SOCKET, SO_REUSEADDR, &yes, sizeof(yes));

  sockaddr_in addr{};
  addr.sin_family = AF_INET;
  addr.sin_addr.s_addr = htonl(crosspoint_simulator::bindAddressHostOrder());
  addr.sin_port = htons(impl_->port);
  if (::bind(impl_->fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) !=
      0) {
    LOG_ERR("WEB", "[SIM] WebServer bind %s:%d failed: %s",
            crosspoint_simulator::bindAddressLabel(), impl_->port,
            strerror(errno));
    ::close(impl_->fd);
    impl_->fd = -1;
    return;
  }
  if (::listen(impl_->fd, 16) != 0) {
    LOG_ERR("WEB", "[SIM] WebServer listen failed: %s", strerror(errno));
    ::close(impl_->fd);
    impl_->fd = -1;
    return;
  }

  impl_->active = true;
  // A transfer is minutes of no user input; without this the host locks the
  // screen, suspends the app, and the socket stops accepting mid-transfer.
  sim_host_screen::setKeepAwake(true);
  impl_->worker = std::thread([this] {
    while (impl_->active) {
      const int client = ::accept(impl_->fd, nullptr, nullptr);
      if (client < 0) {
        if (impl_->active)
          LOG_ERR("WEB", "[SIM] WebServer accept failed: %s", strerror(errno));
        continue;
      }
      setSocketTimeouts(client, HEADER_TIMEOUT_S);
      impl_->activeClient = client;
      // Re-check AFTER publishing the fd: stop() shuts down whatever
      // activeClient names, but if its exchange(-1) ran in the window between
      // accept() and the store above it saw -1 and could not cut this peer,
      // and the body loop below re-arms the 5 s recv timeout on every byte --
      // a dribbling peer would hold join() for effectively unbounded time
      // (static review 2026-09-04). If the server is already stopping, drop
      // this connection now.
      if (!impl_->active) {
        impl_->activeClient = -1;
        ::close(client);
        break;
      }

      std::string raw;
      char buffer[8192];
      const auto headerDeadline = std::chrono::steady_clock::now() +
                                  std::chrono::milliseconds(HEADER_DEADLINE_MS);
      while (raw.find("\r\n\r\n") == std::string::npos) {
        if (std::chrono::steady_clock::now() >= headerDeadline)
          break;
        const ssize_t got = ::recv(client, buffer, sizeof(buffer), 0);
        if (got < 0 && errno == EINTR)
          continue;
        if (got <= 0)
          break;
        raw.append(buffer, static_cast<size_t>(got));
        if (raw.size() > 1024 * 1024)
          break;
      }

      const size_t headerEnd = raw.find("\r\n\r\n");
      if (headerEnd == std::string::npos) {
        impl_->activeClient = -1;
        ::close(client);
        continue;
      }
      // Headers in hand: from here on this socket carries a transfer.
      setSocketTimeouts(client, TRANSFER_TIMEOUT_S);

      std::string body = raw.substr(headerEnd + 4);
      std::istringstream headerStream(raw.substr(0, headerEnd));
      std::string requestLine;
      std::getline(headerStream, requestLine);
      if (!requestLine.empty() && requestLine.back() == '\r')
        requestLine.pop_back();
      std::istringstream requestLineStream(requestLine);
      std::string methodText;
      std::string target;
      requestLineStream >> methodText >> target;

      std::map<std::string, std::string> headers;
      std::string line;
      while (std::getline(headerStream, line)) {
        if (!line.empty() && line.back() == '\r')
          line.pop_back();
        const size_t colon = line.find(':');
        if (colon == std::string::npos)
          continue;
        headers[lower(line.substr(0, colon))] = trim(line.substr(colon + 1));
      }

      // A body this server cannot frame is refused, not silently emptied: a
      // chunked PUT or one with a non-numeric Content-Length used to create
      // a 0-byte file and answer 201 (network hunt 2026-09-04). The chunked
      // refusal is below, once the request's handler is known: a chunked body
      // for a raw handler (a WebDAV PUT) is the firmware's to refuse.
      auto teIt = headers.find("transfer-encoding");
      const bool chunkedBody =
          teIt != headers.end() &&
          lower(teIt->second).find("chunked") != std::string::npos;
      size_t bodyLength = 0;
      auto lengthIt = headers.find("content-length");
      if (lengthIt != headers.end()) {
        const std::string &value = lengthIt->second;
        if (value.empty() ||
            value.find_first_not_of("0123456789") != std::string::npos) {
          sendSimpleResponse(client, 400, "Bad Content-Length");
          impl_->activeClient = -1;
          ::close(client);
          continue;
        }
        bodyLength =
            static_cast<size_t>(std::strtoull(value.c_str(), nullptr, 10));
      }

      // The path is kept as it came off the wire, percent-escapes and all,
      // which is what the device's parser does (arduino-esp32 3.3.7
      // Parsing.cpp:110, `_currentUri = url`). Routes are matched against
      // that raw text and the firmware's WebDAV handler decodes it once
      // itself. Decoding it here as well decoded every WebDAV path twice:
      // curl -T "C++ Primer.epub" sends C%2B%2B%20Primer.epub, the first
      // pass gave "C++ Primer.epub" and the second turned each '+' into a
      // space, so the host card held "C   Primer.epub" where the device
      // holds the real name. A file called "100%25.epub" (sent as
      // 100%2525.epub) landed as "100%.epub" the same way.
      const size_t queryStart = target.find('?');
      const std::string path = target.substr(0, queryStart);
      if (urlDecodeStd(path).find('\0') != std::string::npos) {
        // Everything downstream is a C string; a %00 silently truncated the
        // path and the request ran on the shorter one. An escape that is not
        // two hex digits ("%zz") decodes to NUL as well. The device does not
        // refuse either (it runs on the truncated path); the host does.
        sendSimpleResponse(client, 400,
                           "NUL or a malformed %XX escape in the path");
        impl_->activeClient = -1;
        ::close(client);
        continue;
      }

      impl_->resetRequest();
      impl_->currentClient = client;
      impl_->currentMethod = methodFromString(methodText);
      impl_->currentUri = path.empty() ? "/" : path.c_str();
      impl_->requestContentLength = bodyLength;
      for (const auto &header : headers) {
        impl_->currentHeaders.emplace_back(String(header.first),
                                           String(header.second));
      }
      if (queryStart != std::string::npos)
        parseArgs(target.substr(queryStart + 1), impl_->currentArgs);

      const auto rawHandlers = impl_->rawHandlers(*this);
      const bool hasRawHandlers = !rawHandlers.empty();
      // A chunked body. The device's parser has no chunk support: it reads
      // Content-Length bytes, none when the header is absent (arduino-esp32
      // Parsing.cpp, `_clientContentLength = 0`), and leaves the chunks
      // unread. For a raw handler the same happens here, so the firmware's
      // own answer is what a test sees: it used to store an empty file and
      // answer 201, or 204 over an existing book, on the device alone, while
      // this shim answered 501 for it and hid that (review 2026-11-27). The
      // firmware refuses it now (411, WebDAVHandler::raw). Any other chunked
      // request is still refused here.
      if (chunkedBody && !hasRawHandlers) {
        sendSimpleResponse(client, 501,
                           "Chunked transfer encoding not supported");
        impl_->activeClient = -1;
        ::close(client);
        continue;
      }
      // The cap is on what this server HOLDS. A raw body (WebDAV PUT,
      // curl -T) is streamed to the card one socket buffer at a time, so its
      // size costs no memory and it is not capped -- the device has no cap
      // either. Before the stream existed a PUT was buffered and needed the
      // cap; it then kept refusing a 300 MB curl -T with 413 for no reason
      // (R-13). A buffered body (multipart POST, curl -F) is still held
      // whole, so it keeps the limit, and says which command has none.
      if (bodyLength > MAX_BODY_SIZE && !hasRawHandlers) {
        LOG_ERR("WEB", "[SIM] Request body too large: %zu bytes", bodyLength);
        sendSimpleResponse(
            client, 413,
            "Too large for this kind of upload: the simulator and the app "
            "hold a form upload (curl -F) in memory and stop at 256 MB. "
            "curl -T NAME http://ADDRESS/FOLDER/ has no size limit");
        impl_->activeClient = -1;
        ::close(client);
        continue;
      }
      if (body.size() > bodyLength)
        body.resize(bodyLength);
      // A buffered body is read into ONE allocation of its final size.
      // Growing it by doubling kept the old and the new block alive together
      // at every step (R-13). bodyLength is at most MAX_BODY_SIZE here.
      if (!hasRawHandlers)
        body.reserve(bodyLength);
      // A raw handler (WebDAV PUT) is STREAMED: each recv goes straight to
      // RAW_WRITE and is not kept, so an upload costs one socket buffer rather
      // than the whole body (S-036, the last of its three copies). Everyone
      // else still gets `body` in full, because they parse it after the read.
      size_t received = body.size();
      if (hasRawHandlers) {
        impl_->emitRawEvent(*this, rawHandlers, RAW_START, nullptr, 0);
        for (size_t offset = 0; offset < body.size();
             offset += UPLOAD_CHUNK_SIZE) {
          const size_t currentSize =
              std::min(UPLOAD_CHUNK_SIZE, body.size() - offset);
          impl_->emitRawEvent(*this, rawHandlers, RAW_WRITE,
                              reinterpret_cast<uint8_t *>(&body[offset]),
                              currentSize);
        }
        std::string().swap(body);
      }
      while (received < bodyLength) {
        const ssize_t got = ::recv(client, buffer, sizeof(buffer), 0);
        if (got < 0 && errno == EINTR)
          continue;
        if (got <= 0)
          break;
        const size_t count =
            std::min(static_cast<size_t>(got), bodyLength - received);
        received += count;
        if (hasRawHandlers) {
          for (size_t rawOffset = 0; rawOffset < count;
               rawOffset += UPLOAD_CHUNK_SIZE) {
            const size_t currentSize =
                std::min(UPLOAD_CHUNK_SIZE, count - rawOffset);
            impl_->emitRawEvent(*this, rawHandlers, RAW_WRITE,
                                reinterpret_cast<uint8_t *>(buffer + rawOffset),
                                currentSize);
          }
        } else {
          body.append(buffer, count);
        }
      }
      if (received < bodyLength) {
        LOG_ERR("WEB", "[SIM] Incomplete request body: %zu/%zu bytes",
                received, bodyLength);
        if (hasRawHandlers)
          impl_->emitRawEvent(*this, rawHandlers, RAW_ABORTED, nullptr, 0);
        auto contentTypeIt = headers.find("content-type");
        const std::string contentType =
            contentTypeIt == headers.end() ? "" : contentTypeIt->second;
        if (contentType.find("multipart/form-data") != std::string::npos)
          impl_->emitMultipartAbort();
        sendSimpleResponse(client, 400, "Incomplete request body");
        impl_->activeClient = -1;
        ::close(client);
        continue;
      }
      if (hasRawHandlers)
        impl_->emitRawEvent(*this, rawHandlers, RAW_END, nullptr, 0);

      auto contentTypeIt = headers.find("content-type");
      const std::string contentType =
          contentTypeIt == headers.end() ? "" : contentTypeIt->second;
      impl_->currentContentType = contentType;

      // A raw handler (WebDAV PUT) already consumed the body through RAW_WRITE
      // and reads neither the `plain` arg nor `currentBody`, so those two
      // copies were pure waste -- a 100 MB PUT peaked at ~2.3x the body in RAM
      // on a device the phone runs this shim on (S-036). Make the copies only
      // when a NON-raw handler will actually read them; for a raw handler
      // `body` is already empty, the read above having streamed it.
      if (!hasRawHandlers) {
        if (contentType.find("application/x-www-form-urlencoded") !=
            std::string::npos) {
          parseArgs(body, impl_->currentArgs);
        } else if (!body.empty() && contentType.find("multipart/form-data") ==
                                        std::string::npos) {
          impl_->currentArgs.emplace_back(String("plain"), String(body));
        }
        // The dispatch runs on another thread, so what it needs from this parse
        // travels with the request (a multipart POST's parser reads this).
        // Moved, not copied: nothing below reads `body` again (R-13).
        impl_->currentBody = std::move(body);
      }

      LOG_DBG("WEB", "[SIM] %s %s", methodText.c_str(), target.c_str());

      // Park the request and let handleClient() run the handlers on the
      // firmware's thread, then resume to close the socket.
      {
        std::unique_lock<std::mutex> lock(impl_->dispatchMutex);
        impl_->dispatchPending = true;
        impl_->dispatchDone = false;
        impl_->dispatchCv.notify_all();
        impl_->dispatchCv.wait(lock, [this] {
          return impl_->dispatchDone || impl_->dispatchAbandoned;
        });
      }

      impl_->activeClient = -1;
      ::close(client);
      impl_->resetRequest();
    }
  });
  LOG_DBG("WEB", "[SIM] WebServer running at http://127.0.0.1:%d/",
          impl_->port);
}

// Runs the parked request's handlers. Called ONLY from handleClient(), i.e. on
// whatever thread the firmware polls from -- the main thread, where loop()
// runs and where setjmp() was taken.
WebServer &WebServer::addMiddleware(Middleware::Function fn) {
  impl_->middlewares.push_back(std::move(fn));
  return *this;
}

// Middleware first, in the order added, as on the device: one that answers
// the request (the firmware's hotspot captive-portal redirect) keeps it from
// the routes.
void WebServer::dispatchParkedRequest() {
  std::function<bool(size_t)> run = [&](size_t i) -> bool {
    if (i == impl_->middlewares.size()) {
      dispatchRoutes();
      return true;
    }
    return impl_->middlewares[i](*this, [&run, i] { return run(i + 1); });
  };
  run(0);
}

void WebServer::dispatchRoutes() {
  bool handled = false;
  for (const auto &route : impl_->routes) {
    const bool headMatchesGet =
        impl_->currentMethod == HTTP_HEAD && route.method == HTTP_GET;
    if (route.uri == impl_->currentUri &&
        (route.method == impl_->currentMethod || route.method == HTTP_ANY ||
         headMatchesGet)) {
      const bool isMultipart =
          impl_->currentContentType.find("multipart/form-data") !=
          std::string::npos;
      if (isMultipart && !route.uploadHandler) {
        // A form posted to a route with no upload callback still has fields,
        // and the device reads them into the request's args whatever the
        // route is (arduino-esp32 Parsing.cpp, _parseForm: a part with no
        // filename becomes an arg; a file part is read and dropped when the
        // route cannot take an upload). This shim parsed a form only for a
        // route that had the callback, so the File Transfer page's New
        // Folder, Rename and Move -- each a FormData POST, to /mkdir, /rename
        // and /move -- answered "Missing ..." 400 here and on the iOS app,
        // and worked on the device (review 2026-11-27).
        for (const auto &part :
             parseMultipart(impl_->currentContentType, impl_->currentBody)) {
          if (!part.isFile) {
            impl_->currentArgs.emplace_back(String(part.name),
                                            String(std::string(part.data)));
          }
        }
      } else if (isMultipart) {
        const auto parts =
            parseMultipart(impl_->currentContentType, impl_->currentBody);
        if (parts.empty()) {
          // No boundary, no closing boundary, no name: the upload
          // callback would never run and the route handler would report
          // the PREVIOUS upload's state as this one's success (network
          // hunt 2026-09-04).
          send(400, "text/plain", "Malformed multipart body");
          handled = true;
          break;
        }
        for (const auto &part : parts) {
          if (!part.isFile) {
            impl_->currentArgs.emplace_back(String(part.name),
                                            String(std::string(part.data)));
          }
        }
        for (const auto &part : parts) {
          if (!part.isFile)
            continue;
          impl_->currentUpload.name = part.name.c_str();
          impl_->currentUpload.filename = part.filename.c_str();
          impl_->currentUpload.totalSize = part.data.size();
          impl_->currentUpload.status = UPLOAD_FILE_START;
          impl_->currentUpload.currentSize = 0;
          impl_->currentUpload.buf = nullptr;
          route.uploadHandler();
          for (size_t offset = 0; offset < part.data.size();
               offset += UPLOAD_CHUNK_SIZE) {
            impl_->currentUpload.status = UPLOAD_FILE_WRITE;
            impl_->currentUpload.currentSize =
                std::min(UPLOAD_CHUNK_SIZE, part.data.size() - offset);
            impl_->currentUpload.buf = reinterpret_cast<uint8_t *>(
                const_cast<char *>(part.data.data() + offset));
            route.uploadHandler();
          }
          impl_->currentUpload.status = UPLOAD_FILE_END;
          impl_->currentUpload.currentSize = 0;
          impl_->currentUpload.buf = nullptr;
          route.uploadHandler();
        }
      } else if (route.uploadHandler && route.method != HTTP_GET &&
                 (impl_->currentMethod == HTTP_POST ||
                  impl_->currentMethod == HTTP_PUT ||
                  impl_->currentMethod == HTTP_PATCH ||
                  impl_->currentMethod == HTTP_DELETE) &&
                 impl_->currentContentType.rfind("multipart/", 0) != 0) {
        // The device calls a route's upload callback for a body that is NOT
        // multipart too: arduino-esp32 treats any route that has one as a raw
        // handler (Parsing.cpp "Parse raw"; FunctionRequestHandler::canRaw is
        // true unless the route is a GET, and raw() calls the same callback)
        // -- once to start, once per buffer of the body, once to end. No
        // upload object exists then, and WebServer::upload() there is a null
        // dereference: a reboot. This shim used to skip those calls, so
        // `curl --data-binary @book.epub .../upload` and a bare
        // `curl -X POST .../upload` answered 400 here and panicked a Picco
        // (review 2026-11-27). The calls are made now, and upload() reports a
        // callback that reads it during them; tests/test_blink_upload.sh
        // fails on that report.
        // Cleared by a guard: a callback that threw past a plain assignment
        // would leave every later upload reading the empty one.
        struct NoUpload {
          Impl *impl;
          explicit NoUpload(Impl *i) : impl(i) {
            impl->uploadMissing = true;
            impl->missingUploadRead = false;
          }
          ~NoUpload() { impl->uploadMissing = false; }
        } noUpload{impl_.get()};
        route.uploadHandler();
        for (size_t offset = 0; offset < impl_->currentBody.size();
             offset += UPLOAD_CHUNK_SIZE)
          route.uploadHandler();
        route.uploadHandler();
      }
      route.handler();
      handled = true;
      break;
    }
  }

  if (!handled) {
    for (auto &requestHandler : impl_->requestHandlers) {
      if (requestHandler->canHandle(*this, impl_->currentMethod,
                                    impl_->currentUri) &&
          requestHandler->handle(*this, impl_->currentMethod,
                                 impl_->currentUri)) {
        handled = true;
        break;
      }
    }
  }

  if (!handled) {
    if (impl_->notFoundHandler) {
      impl_->notFoundHandler();
    } else {
      send(404, "text/plain", "Not Found");
    }
  }
}

// The firmware's poll. It used to be empty, and every route handler ran on the
// accept worker instead -- which meant firmware state and the framebuffer were
// mutated with no synchronisation against the render task, and, worse, that
// ESP.restart() reached from a handler (every file transfer ends in
// silentRestart()) called longjmp on the worker against a setjmp taken on the
// main thread. Longjmp across threads is undefined behavior.
//
// Now the worker only accepts and parses; this drains the parked request on the
// caller's thread, which is where the device runs handlers too.
void WebServer::handleClient() {
  std::unique_lock<std::mutex> lock(impl_->dispatchMutex);
  if (!impl_->dispatchPending)
    return;
  impl_->dispatchPending = false;
  lock.unlock();

  // The parked worker MUST be signalled on every exit path, so the signal lives
  // in a scope guard rather than a trailing statement. Route handlers are
  // arbitrary std::function<void()> with no no-throw contract, and this
  // translation unit builds WITH exceptions (unlike the device's
  // -fno-exceptions); a handler that threw std::bad_alloc under memory pressure
  // used to skip the "dispatchDone = true" below, leaving the accept worker
  // parked on its condition variable forever -- one throw and the whole file
  // transfer server hung with no recovery. The guard sets the flag on normal
  // return and on exception unwind alike.
  struct Signal {
    Impl *impl;
    ~Signal() {
      std::lock_guard<std::mutex> done(impl->dispatchMutex);
      impl->dispatchDone = true;
      impl->dispatchCv.notify_all();
    }
  } signal{impl_.get()};

  // Unlocked across the handler: it can take as long as it likes (a file
  // upload, a font download). A handler that calls ESP.restart() does not
  // return at all -- on desktop that is execvp (this process is replaced, guard
  // and all), on iOS a longjmp that skips the guard; the parked worker is
  // orphaned by the reboot either way, which is a leak but not the permanent
  // hang the throw case was. Holding the lock across the handler would instead
  // deadlock the worker on a mutex the restart never releases.
  dispatchParkedRequest();
}

void WebServer::on(const char *uri, int method, std::function<void()> handler) {
  impl_->routes.push_back({String(uri), static_cast<HTTPMethod>(method),
                           std::move(handler), nullptr});
}

void WebServer::on(const char *uri, int method, std::function<void()> handler,
                   std::function<void()> uploadHandler) {
  impl_->routes.push_back({String(uri), static_cast<HTTPMethod>(method),
                           std::move(handler), std::move(uploadHandler)});
}

void WebServer::onNotFound(std::function<void()> handler) {
  impl_->notFoundHandler = std::move(handler);
}

void WebServer::collectHeaders(const char **headers, size_t count) {
  impl_->collectedHeaders.clear();
  for (size_t i = 0; i < count; ++i) {
    if (headers[i])
      impl_->collectedHeaders.emplace_back(headers[i]);
  }
}

void WebServer::stop() {
  impl_->active = false;
  sim_host_screen::setKeepAwake(false);
  // Release a worker parked on a dispatch nobody will drain: after this the
  // firmware is not going to call handleClient() again, and join() below would
  // wait for a request that never runs.
  {
    std::lock_guard<std::mutex> lock(impl_->dispatchMutex);
    impl_->dispatchAbandoned = true;
    impl_->dispatchCv.notify_all();
  }
  if (impl_->fd >= 0) {
    ::shutdown(impl_->fd, SHUT_RDWR);
    ::close(impl_->fd);
    impl_->fd = -1;
  }
  // And the peer the worker is parked on, or join() below waits for it.
  {
    const int client = impl_->activeClient.exchange(-1);
    if (client >= 0)
      ::shutdown(client, SHUT_RDWR);
  }
  if (impl_->worker.joinable())
    impl_->worker.join();
}

void WebServer::addHandler(RequestHandler *handler) {
  impl_->requestHandlers.emplace_back(handler);
}

void WebServer::send(int code, const char *content_type, const char *content) {
  const char *body = content ? content : "";
  const size_t bodyLen = strlen(body);
  impl_->emitHeaders(code, content_type, bodyLen);
  if (impl_->currentMethod != HTTP_HEAD && bodyLen > 0)
    sendAll(impl_->currentClient, body, bodyLen);
}

void WebServer::send_P(int code, const char *content_type, const char *content,
                       size_t len) {
  impl_->emitHeaders(code, content_type, len);
  if (impl_->currentMethod != HTTP_HEAD && content && len > 0)
    sendAll(impl_->currentClient, content, len);
}

void WebServer::sendHeader(const char *name, const char *value, bool first) {
  if (!name)
    return;
  if (first) {
    impl_->pendingHeaders.insert(impl_->pendingHeaders.begin(),
                                 {String(name), String(value ? value : "")});
  } else {
    impl_->pendingHeaders.emplace_back(String(name),
                                       String(value ? value : ""));
  }
}

void WebServer::sendContent(const String &content) {
  sendContent(content.c_str());
}

void WebServer::sendContent(const char *content) {
  const char *body = content ? content : "";
  sendContent(body, strlen(body));
}

void WebServer::sendContent(const char *content, size_t len) {
  if (!impl_->headersSent)
    impl_->emitHeaders(200, "text/plain", len);
  if (impl_->currentMethod != HTTP_HEAD && content && len > 0)
    sendAll(impl_->currentClient, content, len);
}

void WebServer::setContentLength(size_t len) {
  impl_->responseContentLengthUnknown =
      (static_cast<int>(len) == CONTENT_LENGTH_UNKNOWN);
  impl_->responseContentLengthSet = !impl_->responseContentLengthUnknown;
  if (impl_->responseContentLengthSet)
    impl_->responseContentLength = len;
}

int WebServer::method() { return impl_->currentMethod; }
String WebServer::uri() { return impl_->currentUri; }
bool WebServer::hasArg(const char *name) { return impl_->hasArgName(name); }
String WebServer::arg(const char *name) { return impl_->argByName(name); }
String WebServer::arg(int i) {
  return i >= 0 && i < static_cast<int>(impl_->currentArgs.size())
             ? impl_->currentArgs[i].second
             : String("");
}
int WebServer::args() { return static_cast<int>(impl_->currentArgs.size()); }
String WebServer::argName(int i) {
  return i >= 0 && i < static_cast<int>(impl_->currentArgs.size())
             ? impl_->currentArgs[i].first
             : String("");
}
String WebServer::header(const char *name) { return impl_->headerByName(name); }
String WebServer::header(int i) {
  return i >= 0 && i < static_cast<int>(impl_->currentHeaders.size())
             ? impl_->currentHeaders[i].second
             : String("");
}
String WebServer::headerName(int i) {
  return i >= 0 && i < static_cast<int>(impl_->currentHeaders.size())
             ? impl_->currentHeaders[i].first
             : String("");
}
int WebServer::headers() {
  return static_cast<int>(impl_->currentHeaders.size());
}
bool WebServer::hasHeader(const char *name) {
  return impl_->hasHeaderName(name);
}
String WebServer::urlDecode(const String &str) {
  return String(urlDecodeStd(str.s));
}
NetworkClient WebServer::client() {
  if (impl_->currentClient < 0)
    return NetworkClient(-1);
  const int fd = ::dup(impl_->currentClient);
  if (fd < 0)
    LOG_ERR("WEB", "[SIM] Failed to duplicate client socket: %s",
            strerror(errno));
  return NetworkClient(fd);
}
long WebServer::clientContentLength() {
  return static_cast<long>(impl_->requestContentLength);
}
HTTPUpload &WebServer::upload() {
  if (!impl_->uploadMissing)
    return impl_->currentUpload;
  // On the device this returns *nullptr and the first read of it is a load
  // fault. The simulator and the app say so and carry on: what goes back is
  // an empty write, which every upload callback treats as nothing to do.
  if (!impl_->missingUploadRead) {
    impl_->missingUploadRead = true;
    LOG_ERR("WEB",
            "[SIM] upload() read with no upload in progress, by the upload "
            "callback of %s for a body that is not multipart: a null "
            "dereference and a reboot on the device",
            impl_->currentUri.c_str());
  }
  impl_->missingUpload = HTTPUpload{};
  impl_->missingUpload.status = UPLOAD_FILE_WRITE;
  return impl_->missingUpload;
}
