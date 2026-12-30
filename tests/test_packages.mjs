import fs from 'node:fs';
import path from 'node:path';
import {execFileSync} from 'node:child_process';
import {strict as assert} from 'node:assert';
import engine, {fileIo, http} from './platform.mjs';

export async function runPackageTests(test, load, tmp){
  const {validateDepot}=await load('steam/InstallCheck.ts');
  await test('Reject incomplete, mismatched or unsafe Steam manifests',()=>{
    const file={filename:'www/game.js',size:12,flags:0,fileSha1Hex:'f'.repeat(40),
      chunks:[{offset:0,uncompressedSize:12,chunkSha1Hex:'3'.repeat(40)}]};
    const validate=(f,gid='5')=>validateDepot({files:[f],depotId:9,manifestGid:'5'},9,gid);
    assert.equal(validate(file).length,1);
    for (const change of [{filename:'../file'},{size:5},{linkTarget:'other'},{chunks:[]},{fileSha1Hex:''}])
      assert.throws(()=>validate({...file,...change}));
    assert.throws(()=>validate(file,'6'));
  });
  await test('MV imports only matching account slots after backup, blocks races and does not upload', async()=>{
    const {MvSave}=await load('runtime/MvSave.ts');
    const {SteamCloudSyncService}=await load('steam/SteamCloudSyncService.ts');
    const sync=new SteamCloudSyncService();
    const root=path.join(tmp,'mv');
    sync.setSandboxDir(root);
    const slot=path.join(root,'accounts/12345/saves/321/gameinstall/save/file1.rpgsave');
    const {createHash}=await import('node:crypto');
    const sha1Hex=createHash('sha1').update('pc').digest('hex');
    fs.mkdirSync(path.dirname(slot),{recursive:true});
    fs.writeFileSync(slot,'pc');
    const sess={steamId64:'12345',isDemoMode:false};
    const remote={appId:321,filename:'save/file1.rpgsave',rootName:'GameInstall',relativePath:'save/file1.rpgsave',sha1Hex};
    sync.enumerateCloudFiles=async()=>[remote];
    const plan=await sync.planSync(sess,321,[]);
    const changes=await MvSave.collect(plan,async k=>{assert.equal(k,'RPG File1');return 'ABCD'.repeat(10)});
    await assert.rejects(MvSave.collect({...plan,matchingFiles:plan.matchingFiles.concat(plan.matchingFiles)},async()=>null),/多个/);
    await assert.rejects(sync.stageMvCopies({...sess,steamId64:'567'},plan,changes));
    sync.enumerateCloudFiles=async()=>[{...remote,sha1Hex:'2'.repeat(40)}];
    await assert.rejects(sync.stageMvCopies(sess,plan,changes),/变化/);
    assert.equal(fs.readFileSync(slot,'utf8'),'pc');
    sync.enumerateCloudFiles=async()=>[remote];
    await sync.stageMvCopies(sess,plan,changes);
    const dir=path.join(root,'accounts/12345/snapshots/321');
    assert.equal(fs.readFileSync(path.join(dir,fs.readdirSync(dir)[0],'gameinstall/save/file1.rpgsave'),'utf8'),'pc');
    assert.equal(fs.readFileSync(slot,'utf8'),changes[0].content);
    assert.equal((await sync.planSync(sess,321,[])).conflicts.length,1);
  });
  if(!process.env.HGS_UNZIP) return;
  const {WebPackages,TIDE_SHA,TIDE_URL}=await load('runtime/WebPackages.ts');
  const {WebRuntimeBridge}=await load('runtime/WebRuntimeBridge.ts');
  const base=path.join(tmp,'games');
  const zip=path.join(import.meta.dirname,'../games/tide-1.zip');
  const pack=fs.readFileSync(zip);
  engine.expandWebPackage=async(src,dst)=>execFileSync(process.env.HGS_UNZIP,[src,dst],{encoding:'utf8'});
  const stream=(code,body,endFirst)=>({
    on(k,handler){this[k]=handler;},destroy(){},
    async requestInStream(){
      for (let i=0;i<body.length;i+=1024) this.dataReceive(Uint8Array.from(body.subarray(i,i+1024)).buffer);
      if(endFirst)this.dataEnd();else setImmediate(()=>this.dataEnd());
      return code;
    }
  });
  const install=(sha=TIDE_SHA)=>WebPackages.install(base,TIDE_URL,true,'tide',sha,()=>{});
  await test('HTTP failures, corrupt packages and digest mismatches publish nothing',async()=>{
    http.createHttp=()=>stream(404,pack,true);
    await assert.rejects(install(),/404/);
    http.createHttp=()=>stream(200,pack.slice(0,-2),false);
    await assert.rejects(install(),/校验/);
    await assert.rejects(install(''),/ZIP/);
    assert.deepEqual(fs.readdirSync(base),[]);
  });
  await test('HTTP stream / native install / deduplication / disk reload / offline subresources',async()=>{
    http.createHttp=()=>stream(200,pack,false);
    const first=install();
    await assert.rejects(install(),/已有/);
    await first;
    await install();
    const [book]=WebPackages.catalog(base);
    assert.equal(book.digest,TIDE_SHA);
    assert.equal(book.entry,'tide/index.html');
    assert.deepEqual(fs.readdirSync(base),[TIDE_SHA]);
    http.createHttp=()=>{throw Error('offline')};
    const bridge=new WebRuntimeBridge(0,base+'/'+book.digest+'/web','',[],null,()=>{});
    globalThis.WebResourceResponse=class {
      setResponseData(fd){if(typeof fd==='number'){try{this.data=fs.readFileSync(fd)}finally{fs.closeSync(fd)}}}
      setResponseCode(n){this.status=n}
      setResponseMimeType(t){this.type=t}
      setResponseEncoding(){} setResponseHeader(){} setResponseIsReady(){} setReasonMessage(){}
    };
    const origin='https://tide.harmonygal.invalid';
    assert.equal(bridge.configure(origin,book.entry),origin+'/index.html');
    for(const name of ['index.html','story.js','art/platform.svg','art/lin.svg']){
      const response=bridge.handleInterceptRequest(origin+'/'+name+'?v=1');
      assert.equal(response.status,200);
      assert.deepEqual(response.data,fs.readFileSync(path.join(import.meta.dirname,'../games/tide',name)));
    }
    for (const s of ['/%2e%2e/record.json','/%00','/%zz','/a%5c..%5cb'])assert.equal(bridge.handleInterceptRequest(origin+s).status,403);
    assert.equal(bridge.handleInterceptRequest('https://untrusted.invalid/x').status,403);
    assert.equal(bridge.handleInterceptRequest(origin+'/missing').status,404);
    const mirror=base+'-mirror';
    let tries=0;
    http.createHttp=()=>stream(++tries===1?503:200,pack,true);
    await WebPackages.installTide(mirror,()=>{});
    assert.equal(tries,2);
    http.createHttp=()=>{throw Error('unexpected network')};
    await WebPackages.installTide(mirror,()=>{});
    const local=base+'-local';
    await WebPackages.install(local,zip,false,'tide','',()=>{});
    assert.deepEqual(WebPackages.catalog(local),[book]);
  });
}
