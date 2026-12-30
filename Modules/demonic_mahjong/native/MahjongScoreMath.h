#ifndef MGT_MAHJONG_SCORE_MATH_H
#define MGT_MAHJONG_SCORE_MATH_H
#include <stdbool.h>
#include <stdint.h>

typedef struct { uint32_t flags, high, low, middle; } ScoreDecimal;
_Static_assert(sizeof(ScoreDecimal)==16,"Decimal register ABI");
typedef struct { ScoreDecimal base, fan, independent, rawFan; } ScoreParts;
_Static_assert(sizeof(ScoreParts)==64,"scoring tuple ABI");
typedef enum { SCORE_CALC_FAILED, SCORE_CALC_OK, SCORE_CALC_OVERFLOW } ScoreCalculation;
typedef ScoreCalculation (*ScoreMathOperation)(ScoreDecimal,ScoreDecimal,ScoreDecimal *);
typedef struct { ScoreMathOperation add,subtract,multiply; } ScoreMath;
static const ScoreDecimal scoreMax={0,UINT32_MAX,UINT32_MAX,UINT32_MAX};
static bool scorePositive(ScoreDecimal number) {
    return !(number.flags&UINT32_C(0x80000000))&&(number.high||number.middle||number.low);
}
static bool scoreValid(ScoreDecimal number) {
    return !(number.flags&UINT32_C(0x7f00ffff))&&((number.flags>>16)&255)<=28;
}
static ScoreDecimal scoreWhole(int64_t value) {
    uint64_t exact=(uint64_t)value;
    return (ScoreDecimal){0,0,(uint32_t)exact,(uint32_t)(exact>>32)};
}
static ScoreDecimal scoreFactor(int64_t points) { return (ScoreDecimal){2u<<16,0,(uint32_t)points,0}; }
static ScoreDecimal scoreApplyFactor(ScoreMath math,ScoreDecimal current,int64_t points) {
    if(points==100)return current;
    ScoreDecimal changed;
    ScoreCalculation result=math.multiply(current,scoreFactor(points),&changed);
    return result==SCORE_CALC_OK?changed:result==SCORE_CALC_OVERFLOW&&scorePositive(current)?scoreMax:current;
}
static ScoreParts scoreTransformParts(ScoreMath math,ScoreParts result,int64_t base,int64_t rawFan,int64_t ordinary,int64_t independent) {
    if(base>=0)result.base=scoreWhole(base);
    if(rawFan>=0){
        ScoreDecimal buff,total;
        if(math.subtract(result.fan,result.rawFan,&buff)==SCORE_CALC_OK&&
            math.add(buff,scoreWhole(rawFan),&total)==SCORE_CALC_OK)
            result.fan=total; // preserve original raw fan for non-scoring consumers
    }
    result.fan=scoreApplyFactor(math,result.fan,ordinary);
    result.independent=scoreApplyFactor(math,result.independent,independent);
    return result;
}
#endif
