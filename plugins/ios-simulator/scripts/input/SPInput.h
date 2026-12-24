#pragma once

// One handle per booted simulator. Send and close on the same serial queue.
// Coordinates are normalized in the simulator's native screen, origin top left.
// Phase is 0 for down, 1 for drag and 2 for up. Close releases a held finger.
void * _Nullable SPInputCreate(const char * _Nonnull udid);
void SPInputSend(void * _Nullable client, double x, double y, int phase);
void SPInputHome(void * _Nullable client);
// A complete press and release, delivered only to the targeted simulator.
typedef enum { SPKeyHome, SPKeyLock, SPKeyVolumeUp, SPKeyVolumeDown } SPKey;
int SPInputPress(void * _Nullable client, SPKey key);
void SPInputClose(void * _Nullable client);
