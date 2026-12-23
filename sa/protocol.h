#pragma once
#include <stdint.h>

// Shared by DisplayDeck and the payload it loads into the Dock.

#define DD_SA_SOCKET_PATH_FORMAT "/tmp/displaydeck-sa_%s.socket"

typedef enum : uint8_t {
    DDSAWindowAlpha = 0x07,
    DDSAWindowBlur  = 0x08,
    DDSAWindowLevel = 0x09,
} DDSAOpcode;

typedef struct __attribute__((packed)) {
    int16_t length; // of everything after this field
    uint8_t opcode;
    uint32_t window;
    union {
        float alpha;
        int32_t blurRadius;
        int32_t level;
    };
} DDSAMessage;

#define DD_SA_MESSAGE_LENGTH ((int16_t)(sizeof(DDSAMessage) - sizeof(int16_t)))
