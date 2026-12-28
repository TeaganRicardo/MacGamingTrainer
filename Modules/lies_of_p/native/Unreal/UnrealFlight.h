#ifndef MGT_UNREAL_FLIGHT_H
#define MGT_UNREAL_FLIGHT_H

#include <math.h>
#include <stdbool.h>

// UE uses centimeters and Z-up. The pawn already supplies movement in world
// space, including camera yaw. Rotate the forward axis only, never the strafe
// axis. Keep analog magnitude and limit diagonal speed to one full input.
typedef struct { float x, y, z; } MGTUnrealVector;
typedef struct { float pitch, yaw, roll; } MGTUnrealRotator;
static inline bool mgt_unreal_flight_delta(MGTUnrealVector input, MGTUnrealRotator view,
                                          int vertical, float speed, float seconds,
                                          MGTUnrealVector *out) {
    if (!out || vertical < -1 || vertical > 1 || !isfinite(speed) || speed <= 0 ||
        !isfinite(seconds) || seconds <= 0 || !isfinite(input.x) || !isfinite(input.y) ||
        !isfinite(input.z) || !isfinite(view.pitch) || !isfinite(view.yaw) ||
        fabsf(input.x) > 8 || fabsf(input.y) > 8 || fabsf(input.z) > 8) return false;
    float yaw = remainderf(view.yaw, 360.f) * 0.01745329252f;
    float pitch = remainderf(view.pitch, 360.f);
    // A small dead zone keeps the normal over-the-shoulder camera level.
    float bend = vertical ? 0 : copysignf(fminf(90, fmaxf(0, fabsf(pitch) - 12) * (90.f / 78)), pitch);
    float radians = bend * 0.01745329252f;
    float dx = cosf(yaw), dy = sinf(yaw);
    float forward = input.x * dx + input.y * dy;
    float turn = forward * (cosf(radians) - 1);
    float x = input.x + turn * dx, y = input.y + turn * dy;
    float z = vertical ? (float)vertical : forward * sinf(radians);
    float magnitude = sqrtf(x*x + y*y + z*z);
    float distance = speed * fminf(seconds, .05f) / fmaxf(1, magnitude);
    if (!isfinite(distance)) return false;
    *out = (MGTUnrealVector){x*distance, y*distance, z*distance};
    return true;
}
#endif
