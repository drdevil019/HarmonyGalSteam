// This exact script runs both in headless Chrome and the no-browser node test.
function exercise(game) {
  const $=id=>game.document.getElementById(id);
  const press=word=>{
    const btn=Array.from($('actions').children).find(el=>el.textContent.startsWith(word));
    if(!btn)throw Error('missing choice '+word+' on '+$('who').textContent);
    btn.click();
  };
  const go=(...words)=>words.forEach(press);
  const next=()=>press('继续');
  const start=()=>{press('开始');next();next();next();};
  const notes=()=>{go('调查月台','继续','调查潮位簿','继续')};
  const ending=id=>{if(!$('who').textContent.startsWith('结局'+id))throw Error('ending '+id+' not reached');$('title').click()};
  start();press('先试');notes();press('247');next();press('724');next();ending('一');
  start();press('先试');notes();press('274');next();next();press('念出');next();ending('二');
  start();press('问她');next();next();press('把现在');next();notes();
  $('save').click();press('271');$('back').click();press('274');next();next();press('照着');next();press('和她');next();ending('三');
  $('load').click();press('274');next();next();press('照着');next();press('留下');next();ending('四');
  if(!$('clock').textContent.includes('4/4'))throw Error('collection lost');
}
