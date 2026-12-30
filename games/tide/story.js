'use strict';
// Numbers in the timetable are information the player can actually use.
const nodes = {
 start:['我','拆站前夜，我来白岬取回父亲的遗物。候车室里，十年没见的林澈递给我一张湿透的车票。','ticket'],
 ticket:['林澈','“别急着撕。你爸留给我们的。看背面。”','letter'],
 letter:['车票背面','「十八点四十，最后一班车。替我把没播完的那句话，送到海的另一头。」','ask'],
 ask:['林澈','“明早我要去北岛修灯塔。今晚，陪我当一次末班车的播音员吧？”',
 [['问她为什么从没回信','letters'],['先试试广播台','panel']]],
 letters:['我','“这些年，我往站里寄了十九封信。”\n她从大衣里摸出一个橡皮筋捆住的信封包。最上面那封写着我的旧地址。','reason'],
 reason:['林澈','“我也寄了十九封。你搬家那天，连新地址也没留。你看，邮戳上全是退回。”','reply'],
 reply:['我','那几年我一直以为，先走的人就不配再问她好不好。',[['把现在的地址写在她手心','hand'],['把信收好，道声抱歉','panel']]],
 hand:['林澈','“下次，我自己去敲门。” 她没有把手抽回去。','panel'],
 panel:['广播室','备用电池只够调查两处。旋钮缺了刻度，玻璃下压着一行小字，三个数字分别来自站台、潮位和车次。',[]],
 platform:['月台','白岬只有两座站台。面向海的二号站台，站牌上有一道笔直的刻痕。父亲曾让我踮脚靠着它量身高。','panel'],
 tide:['潮位簿','末次满潮记录是七米。旁边挤着一行孩子气的小字，“林澈长大后要当灯塔守，给迷路的船指路。”','panel'],
 train:['时刻表','老式翻牌器卡在末班车的车次 014。值班手册提醒，车次只取个位。','panel'],
 dial:['林澈','“转错两次就会熔断。你听，我给你打拍子。”\n站台编号 · 满潮米数 · 车次末位',[]],
 again:['收音机','滋啦一声，红灯亮了。林澈把耳朵贴到机箱旁，“还有一次。别怕。”','dial'],
 dark:['我','保险丝熔了。浪涛里只剩下铁轨轻轻震动的声音。我们挨着坐到天亮，最后一班车始终没有来。','end0'],
 signal:['旧录音','“白岬站提醒您……今夜因风暴停运。已经出发的船，看到北岛灯塔三次短闪，请调头。”','voice'],
 voice:['我','十年前那场风暴，父亲守在广播台直到海水没过桌面。原来他没说完的，是一句返航通知。','flash'],
 flash:['林澈','“你看海上！今夜也有船在等。”\n雾里传来一长两短的汽笛。一束手电，一支话筒，还有半分钟。',[['照着录音打出三次短闪','light'],['念出最后一班车的到站时间','ghost']]],
 ghost:['广播室','我报出十八点四十。空荡的车站忽然挤满十年前的旅客。父亲站在最后一节车厢里，隔着雨幕，冲我挥了挥手。','end1'],
 light:['林澈','“船转头了！看到了吗？”\n远处一艘白色邮轮沿着灯光驶回港口。天边有一线橘色。','dawn'],
 dawn:['码头','黎明，林澈把两张北岛船票摊在我面前。',[['和她去北岛','island'],['留下来，把车站改成邮局','post']]],
 island:['我','她在新灯塔门上钉了两块小木牌，一块刻着她的名字，一块空着。我接过刻刀，第一次为自己写下了一个不会再变的地址。','end2'],
 post:['林澈','“那就说好了。每次换班，我都坐第一班船回来寄信。” 她笑了，“收件人就在窗口，省下邮费请他吃冰。”','end3'],
 end0:['结局一　长夜','后来拆站时，我在废铁里找到保险丝盒。盒盖上刻着三个数字，二、七、四。'],
 end1:['结局二　回程','那张湿车票干透以后，背面多了一行父亲的字。\n「到家就好。」'],
 end2:['结局三　同一盏灯','次年夏天，我们给每封退回的信盖上新邮戳。三十八封，全部送达。'],
 end3:['结局四　白岬邮局','第一封寄往北岛的信只有五个字。\n「周日吃什么？」']
};
const $=id=>document.getElementById(id);
let data=null, historyStack=[], medals=[], warning='';
function read(k, fallback) {
  try { return JSON.parse(localStorage.getItem('tide.1.'+k)) ?? fallback; }
  catch { warning='本机存储不可用'; return fallback; }
}
function write(k,v) {
  try { localStorage.setItem('tide.1.'+k,JSON.stringify(v)); return true; }
  catch { warning='进度未能保存'; return false; }
}
function valid(s){return s&&Object.hasOwn(nodes,s.at)&&Array.isArray(s.notes)&&s.notes.every(x=>['platform','tide','train'].includes(x));}
function go(key){
  if(data) historyStack.push(JSON.stringify(data));
  if(!data) data={notes:[],heart:false,miss:0};
  if(key==='hand') data.heart=true;
  if(['platform','tide','train'].includes(key)) data.notes.push(key);
  if(key==='panel' && data.notes.length>=2) key='dial';
  if(key==='again' && ++data.miss>1) key='dark';
  data.at=key;
  if(key.startsWith('end')&&!medals.includes(key)){medals.push(key); write('medals',medals);}
  render();
}
function choice(label,action){
  const b=document.createElement('button');
  b.textContent=label;
  b.onclick=()=>{if(b.parentNode===$('actions'))action();};
  $('actions').appendChild(b);
}
function restore(s){ if(valid(s)){historyStack=[];data=s;render();} }
function menu(){data=null;historyStack=[];render();}
function render(){
  const key=data?.at;
  $('actions').replaceChildren();
  $('cover').style.display=data?'none':'block';
  $('save').disabled=!data;
  $('load').disabled=!valid(read('slot'));
  $('back').disabled=!historyStack.length;
  $('title').disabled=!data;
  $('msg').textContent=warning;
  $('lin').className=['panel','platform','train','tide','dark','signal','ghost','end0','end1'].includes(key)?'away':'';
  const sunrise=['dawn','post','island','end2','end3'].includes(key);
  const night=['panel','platform','train','tide','dial','again','signal','voice','flash','ghost','dark','end0','end1'].includes(key);
  $('sky').className=sunrise?'sun':night?'night':'';
  $('clock').textContent=(sunrise?'05:16　北岛渡口':night?'18:39　白岬站':'18:15　白岬站')+'　✧ '+medals.length+'/4';
  if(!data){
    $('who').textContent='序　/　两个人的返航通知';
    $('line').textContent='今夜，海边的小站将播出最后一则广播。';
    choice('开始新故事',()=>go('start'));
    const s=read('auto');
    if(valid(s))choice('继续 · '+nodes[s.at][0],()=>restore(s));
    return;
  }
  write('auto',data);
  const [speaker,line,options]=nodes[key];
  $('who').textContent=speaker;
  $('line').textContent=line;
  if(key==='panel'){
    for(const k of ['platform','tide','train'])if(!data.notes.includes(k))choice('调查'+nodes[k][0],()=>go(k));
  }else if(key==='dial'){
    $('line').textContent+='\n笔记　'+data.notes.map(k=>({platform:'站台 2',tide:'潮位 7',train:'车次 4'})[k]).join('　');
    for(const code of ['247','274','724','271'])choice(code,()=>go(code==='274'?'signal':'again'));
  }else if(!options){
    choice('回到标题',menu);
  }else if(typeof options==='string'){
    choice('继续　›',()=>go(options));
  }else for(const [label,next] of options){
    if(next==='island'&&!data.heart){$('line').textContent+='\n我没勇气接第二张。也许从前，我该把新地址告诉她。';continue;}
    choice(label,()=>go(next));
  }
  $('msg').textContent=warning;
}
$('save').onclick=()=>{if(data&&write('slot',data)){render();$('msg').textContent='已存档';}else $('msg').textContent=warning;};
$('load').onclick=()=>restore(read('slot'));
$('back').onclick=()=>{if(historyStack.length){data=JSON.parse(historyStack.pop());render();}};
$('title').onclick=menu;
const unlocked=read('medals',[]);
if(Array.isArray(unlocked))medals=unlocked.filter(k=>/^end[0-3]$/.test(k));
menu();
