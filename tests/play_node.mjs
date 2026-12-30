import vm from 'node:vm';
import fs from 'node:fs';
import assert from 'node:assert/strict';
const saves = new Map();
function boot(){
  const nodes={};
  function element(){
    return {children:[],style:{},click(){assert(!this.disabled); this.onclick()},
      appendChild(b){b.parentNode=this;this.children.push(b)},replaceChildren(){this.children=[]}};
  }
  const env={document:{getElementById:id=>nodes[id]??=element(),createElement:element},
    localStorage:{setItem:(k,v)=>saves.set(k,v),getItem:k=>saves.get(k)||null}};
  vm.runInNewContext(fs.readFileSync('games/tide/story.js','utf8'),env);
  return env;
}
const play=vm.runInNewContext(fs.readFileSync('tests/play_tide.js','utf8')+'\nexercise');
play(boot());
const restart=boot();
restart.document.getElementById('actions').children[1].click();
assert.match(restart.document.getElementById('who').textContent,/结局四/);
restart.document.getElementById('load').click();
assert.ok(restart.document.getElementById('actions').children.some(b=>b.textContent==='274'));
console.log('Four endings, rewind, manual save and relaunch PASS');
