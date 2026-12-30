#ifndef MGT_MAHJONG_TILE_FACES_H
#define MGT_MAHJONG_TILE_FACES_H
#include <stdbool.h>
#include <stdint.h>

// The installed PaiMian has four independent typed words; get_ID is only its
// number word, not a unique face ID. Standard faces use exactly one family.
static int32_t tileFaceCode(int32_t suit, int32_t number, int32_t wind, int32_t dragon) {
    if (suit >= 1 && suit <= 3 && number >= 1 && number <= 9 && wind == 0 && dragon == 0)
        return (suit-1)*9+number;
    if (suit == 0 && number == 0 && wind >= 1 && wind <= 4 && dragon == 0) return 27+wind;
    if (suit == 0 && number == 0 && wind == 0 && dragon >= 1 && dragon <= 3) return 31+dragon;
    return 0;
}
#endif
