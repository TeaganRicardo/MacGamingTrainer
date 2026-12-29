#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "MahjongScoreMath.h"

// Test the same transformation policy with exact scaled integer arithmetic.
// The production binding invokes real System.Decimal add/subtract/multiply.
static int64_t scaled(ScoreDecimal v) {
    assert(!v.high&&!v.middle&&scoreValid(v));
    int64_t n=(int64_t)v.low*100;
    for(unsigned i=0;i<(v.flags>>16&255);++i)n/=10;
    return v.flags>>31?-n:n;
}
static ScoreDecimal decimal(int64_t n) {
    return (ScoreDecimal){2u<<16|(n<0?UINT32_C(0x80000000):0),0,(uint32_t)(n<0?-n:n),0};
}
static ScoreCalculation add(ScoreDecimal a,ScoreDecimal b,ScoreDecimal *r){*r=decimal(scaled(a)+scaled(b));return SCORE_CALC_OK;}
static ScoreCalculation subtract(ScoreDecimal a,ScoreDecimal b,ScoreDecimal *r){*r=decimal(scaled(a)-scaled(b));return SCORE_CALC_OK;}
static ScoreCalculation multiply(ScoreDecimal a,ScoreDecimal b,ScoreDecimal *r){*r=decimal(scaled(a)*scaled(b)/100);return SCORE_CALC_OK;}
static ScoreCalculation fail(ScoreDecimal a,ScoreDecimal b,ScoreDecimal *r){(void)a;(void)b;(void)r;return SCORE_CALC_FAILED;}
int main(void) {
    ScoreMath math={add,subtract,multiply};
    ScoreParts original={scoreWhole(10),scoreWhole(9),scoreWhole(2),scoreWhole(6)};
    ScoreParts actual=scoreTransformParts(math,original,-1,-1,100,100);
    assert(!memcmp(&original,&actual,sizeof(actual)));
    actual=scoreTransformParts(math,original,0,4,150,175);
    assert(scaled(actual.base)==0&&scaled(actual.fan)==1050&&scaled(actual.independent)==350&&scaled(actual.rawFan)==600);
    // Raw fan override changes only scoring contribution: native +3 buff is retained.
    actual=scoreTransformParts(math,original,-1,0,100,100);
    assert(scaled(actual.fan)==300&&scaled(actual.rawFan)==600&&scaled(actual.base)==1000);
    // A legitimate zero factor never behaves as a release sentinel.
    actual=scoreTransformParts(math,original,-1,-1,0,100);
    assert(scaled(actual.fan)==0&&scaled(actual.independent)==200);
    ScoreMath failed={fail,fail,fail};
    actual=scoreTransformParts(failed,original,-1,3,175,300);
    assert(!memcmp(&original,&actual,sizeof(actual)));
    assert(scorePositive(scoreWhole(1))&&!scorePositive(decimal(0))&&!scorePositive(decimal(-100)));
    ScoreDecimal exact=scoreWhole(INT64_C(1000000000000000));
    assert(exact.low==(uint32_t)INT64_C(1000000000000000)&&exact.middle==(uint32_t)(INT64_C(1000000000000000)>>32));
    puts("demonic_mahjong_exact_score_components_ok");
    return 0;
}
