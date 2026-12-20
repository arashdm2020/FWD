import test from "node:test";
import assert from "node:assert/strict";
import {createKYC} from "../public/production/kyc.js";

class Node {
    children=[]; handlers=new Map(); hidden=false; open=false; value=""; textContent="";
    addEventListener(name,fn){this.handlers.set(name,fn);}
    setAttribute(name,value){this[name]=value;}
    append(...children){this.children.push(...children);}
    replaceChildren(...children){this.children=children;}
    showModal(){this.open=true;}
    close(){this.open=false;}
    reset(){}
}
test("KYC approval requires a verified fingerprint and retries the same decision",async()=>{
    const nodes=new Map();
    const get=id=>{if(!nodes.has(id)) nodes.set(id,new Node());return nodes.get(id);};
    globalThis.document={getElementById:get,createElement:()=>new Node()};
    const id="89000000-0000-4000-8000-000000000011";
    const attempts=[];
    const request=async(path,options)=>{
        if(path==="/v1/identity/verification") return {ok:true,data:[]};
        if(path==="/v1/admin/identity/verification") return {ok:true,data:[{id,evidence_ref:"evidence-1"}]};
        assert.equal(path,"/v1/admin/identity/verification/"+id+"/decision");
        attempts.push(options.body);
        if(attempts.length===1) throw Error("connection lost");
        return {ok:true};
    };
    const kyc=createKYC({request});
    await kyc.open();
    const card=get("kyc-queue").children[0];
    const [,reason,digest,approve]=card.children;
    reason.value="Evidence verified";
    approve.onclick();
    assert.equal(get("kyc-dialog").open,false);
    digest.value="a".repeat(64);
    approve.onclick();
    assert.equal(get("kyc-dialog").open,true);
    await get("kyc-confirm").onclick();
    assert.match(get("kyc-summary").textContent,/unknown/);
    await get("kyc-confirm").onclick();
    assert.equal(attempts.length,2);
    assert.equal(attempts[0],attempts[1]);
    assert.deepEqual(JSON.parse(attempts[0]),{approved:true,reason:"Evidence verified",identityDigest:"a".repeat(64)});
    assert.equal(get("kyc-dialog").open,false);
});
