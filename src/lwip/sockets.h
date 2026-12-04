#pragma once
// Host stand-in for ESP-IDF's lwIP socket header: the host's BSD sockets have
// the same API. Firmware UDP discovery uses a plain socket (upstream 2ec01c966).
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
