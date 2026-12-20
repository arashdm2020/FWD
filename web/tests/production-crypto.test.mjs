import test from "node:test";
import assert from "node:assert/strict";
import {nativeUnits} from "../public/production/crypto-deposits.js";

test("USDT amounts use exact six-place integer units",()=>{
    assert.equal(nativeUnits("10.000001"),"10000001");
    assert.equal(nativeUnits("0.000001"),"1");
    assert.equal(nativeUnits("999999999999999999999999.999999"),"999999999999999999999999999999");
    for (const value of ["0","-1","1e3","1.0000001","01","NaN",""]) assert.equal(nativeUnits(value),null);
});
