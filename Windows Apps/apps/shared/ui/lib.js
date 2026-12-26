const $=q=>document.querySelector(q),$$=q=>document.querySelectorAll(q),E=(t,c,x)=>{const e=document.createElement(t);if(c)e.className=c;if(x!=null)e.textContent=x;return e};
const live=!!(window.ipc&&window.ipc.postMessage),send=(d,v)=>{if(live)window.ipc.postMessage(JSON.stringify({do:d,v:v===undefined?null:v}))};
const box=(id,x,w)=>{const e=$(id);e.setAttribute('x',x);e.setAttribute('width',w)};
const pic=src=>{const i=new Image;i.src=src;i.alt='';return i};
let S={};
window.got=m=>m.fn?window[m.fn](...m.args):set(m.set);
function say(el,key,make){if(el.dataset.t===key)return;el.dataset.t=key;make();el.classList.remove('swap');void el.offsetWidth;el.classList.add('swap')}
// Draws the screen in its real shape, with the middle w pixels for the game. Returns where the parts begin and end.
function split(w){const[W,H]=S.screen&&S.screen[0]?S.screen:[5120,1440],k=Math.max(.52,Math.min(1,W/H*9/32)),p=420*k,l=440-p,r=440+p,g=p*Math.min(w/W,1),a=440-g,b=440+g,d=32*k,f=33*k;
 $('#panel path').setAttribute('d',`M${l+4} 18Q440 ${18+d} ${r-4} 18Q${r} 18 ${r} 24V242Q${r} 248 ${r-6} 248Q440 ${248-d} ${l+6} 248Q${l} 248 ${l} 242V24Q${l} 18 ${l+4} 18Z`);
 $('#frame').setAttribute('d',`M${l} 11Q440 ${11+f} ${r} 11Q${r+8} 11 ${r+8} 20V247Q${r+8} 256 ${r} 256Q440 ${256-f} ${l} 256Q${l-8} 256 ${l-8} 247V20Q${l-8} 11 ${l} 11Z`);
 box('#shade',l,2*p);for(const[i,x,e]of[['#offL',l,a],['#hitL',l,a],['#offC',a,b],['#offR',b,r],['#hitR',b,r]])if($(i))box(i,x,e-x);
 $('#s1').setAttribute('x',a-2);$('#s2').setAttribute('x',b-2);return[a,b,l,r]}
$('#drag').onmousedown=e=>{if(e.button==0)send('drag')};$('#min').onclick=()=>send('min');$('#close').onclick=()=>send('close');
addEventListener('contextmenu',e=>e.preventDefault());addEventListener('dragstart',e=>e.preventDefault());
