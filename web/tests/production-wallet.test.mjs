import { test } from "node:test";
import assert from "node:assert/strict";
import { createWallet, validQuote } from "../public/production/wallet.js";

const actor = "11111111-1111-4111-8111-111111111111";
const recipient = "22222222-2222-4222-8222-222222222222";
const quoteID = "33333333-3333-4333-8333-333333333333";
const party = {id:recipient, username:"recipient"};
const reference = "TR-00000001-001-01-00001";
const quote = () => ({id:quoteID, recipient:party, currency:"USD", principal:"10.000001",
    fee:"0.100000",total:"10.100001",net:"10.000001",expiresAt:new Date(Date.now()+120000).toISOString()});

class Node {
    handlers = new Map();
    children = [];
    hidden = false;
    disabled = false;
    open = false;
    value = "";
    textContent = "";
    addEventListener(name, fn) { this.handlers.set(name, fn); }
    replaceChildren(...children) { this.children = children; }
    append(...children) { this.children.push(...children); }
    showModal() { this.open = true; }
    close() { this.open = false; }
    reset() {}
    fire(name) { return this.handlers.get(name)?.({preventDefault(){}}); }
}
test("quote contract preserves six-place server decimal strings", () => {
    assert.equal(validQuote(quote()), true);
    assert.equal(validQuote({...quote(), total:10.1}), false);
    assert.equal(validQuote({...quote(), fee:"1e-2"}), false);
    assert.equal(validQuote({...quote(), expiresAt:"invalid"}), false);
    assert.equal(validQuote({...quote(), currency:"BTC"}), false);
});
test("wallet disabled state and same-key recovery after unknown outcome", async () => {
    const nodes = new Map(), saved = new Map();
    const $ = id => { if (!nodes.has(id)) nodes.set(id,new Node()); return nodes.get(id); };
    globalThis.document = {getElementById:$, createElement:()=>new Node()};
    globalThis.sessionStorage = {
        setItem:(key,value)=>saved.set(key,value),
        getItem:key=>saved.get(key) ?? null,
        removeItem:key=>saved.delete(key)
    };
    let enabled = false, attempts = [], expired = false;
    const request = async (p, opts) => {
        if (p === "/v1/wallet") return enabled ? {ok:true,data:[{currency:"USD",available:"100.000001",reserved:"0.000000"}]} : {ok:false,status:405};
        if (p === "/v1/activity") return {ok:true,data:[]};
        if (p.startsWith("/v1/recipients/resolve?")) return {ok:true,data:party};
        if (p === "/v1/transfers/preview") {
            assert.deepEqual(JSON.parse(opts.body), {recipientId:recipient,currency:"USD",amount:"10.000001"});
            return {ok:true,data:quote()};
        }
        if (p === "/v1/transfers/confirm") {
            attempts.push({key:opts.headers["Idempotency-Key"],body:opts.body});
            if (attempts.length === 1) throw new Error("connection lost");
            return {ok:true,data:{reference}};
        }
        throw new Error("unexpected API route");
    };
    const options = {request,language:()=>"en",onExpired:()=>{expired=true;}};
    let wallet = createWallet(options);
    await wallet.open({id:actor});
    assert.equal($("wallet").hidden,true);
    assert.equal($("financial-notice").hidden,false);
    enabled = true;
    await wallet.open({id:actor});
    assert.equal($("wallet").hidden,false);
    assert.equal($("balances").children[0].children[1].textContent,"100.000001");
    $("recipient").value = "recipient";
    $("currency").value = "USD";
    $("amount").value = "10.000001";
    await $("transfer-form").fire("submit");
    assert.equal($("confirmation").open,true);
    assert.equal(attempts.length,0);
    await $("confirm").fire("click");
    assert.match($("confirm-status").textContent,/unknown/);
    assert.equal($("dismiss").hidden,true);
    assert.equal(saved.size,1);
    wallet = createWallet(options);
    await wallet.open({id:actor});
    assert.equal($("confirmation").open,true);
    await $("confirm").fire("click");
    assert.deepEqual(attempts[0],attempts[1]);
    assert.equal(saved.size,0);
    assert.equal($("confirmation").open,false);
    assert.match($("wallet-status").textContent,new RegExp(reference));
    assert.equal(expired,false);
});
