#pragma once

#include <functional>

// The mouse's own movement, without the speed-up macOS adds to the pointer.
// Games get the same on Windows, so aiming feels the same on both.

// Calls the handler on the main thread each time a mouse moves.
void macStartRawMouse(std::function<void(int dx, int dy)> moved);
void macStopRawMouse();

// The same movement also arrives as a pointer movement. Returns false if a raw
// mouse already reported it. A trackpad reports pointer movements only, so those
// come back true, with what was held back while that was not yet clear.
bool macIsPointerMovementOnly(int* dx, int* dy);
