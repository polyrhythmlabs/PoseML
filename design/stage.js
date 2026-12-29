// Shared drawing helpers for the mockups, taken from the locked balanced.html.
const R=window.ROUTINE,W=390,H=780,LANE=128,TAU=Math.PI*2,calm=matchMedia('(prefers-reduced-motion: reduce)').matches;
const F='900 $px "Big Shoulders Display",Impact,sans-serif',LABEL=['Miss','OK','Good','Great','Perfect'],PTS=[0,.3,.6,.85,1];
const RGB=['160,146,196','226,216,204','255,238,190','255,217,120','255,186,56'],GOLD='255,214,72',SIZE=[56,56,66,78,90];
let BLUE='88,211,242',PINK='255,120,176';
const SCRIPT=[2,3,3,4,3,4,4,3,4,4,4,3,4,4,4,4,4,4,3,4,1,3,0,2,3,4,3,4,4,4,4,3,4,4];
let gi=0;const moves=R.moves.map((m,i)=>({a:m[0],b:m[1],k:m[2],gold:!!m[3],r:m[3]?[4,3,4,0,4][gi++%5]:SCRIPT[i%SCRIPT.length]})),maxP=moves.reduce((s,m)=>s+(m.gold?2:1),0);
const clamp=(x,a=0,b=1)=>Math.max(a,Math.min(b,x)),mix=(a,b,f)=>a+(b-a)*f,rnd=n=>{const x=Math.sin(n*127.1+11.7)*43758.5453;return x-Math.floor(x)};
const search=(arr,t,f=x=>x)=>{let lo=0,hi=arr.length;while(lo<hi){const m=(lo+hi)>>1;f(arr[m])<=t?lo=m+1:hi=m}return lo-1};
function pose(t){const i=clamp(search(R.frames,t,f=>f[0]),0,R.frames.length-1),a=R.frames[i],b=R.frames[i+1];if(!a[1].length)return null;
 const u=b&&b[1].length?clamp((t-a[0])/(b[0]-a[0])):0,q=u?b:a;return{p:a[2].map((_,j)=>[mix(a[1][j*2],q[1][j*2],u),mix(a[1][j*2+1],q[1][j*2+1],u)]),c:a[2].map((v,j)=>Math.min(v,q[2][j]))}}
// joints: 5-10 arms, 11-16 legs, 17 head 18 neck 19 hip, 20/21 toes
const BONES=[[17,18,0],[18,19,0],[18,5,1],[5,7,1],[7,9,1],[18,6,2],[6,8,2],[8,10,2],[19,11,1],[11,13,1],[13,15,1],[15,20,1],[19,12,2],[12,14,2],[14,16,2],[16,21,2]];
// follow camera, same framing rule as the app's FollowCam
const cam=(()=>{const v=R.frames.filter(f=>f[1].length),hs=v.map(f=>{const y=f[2].map((c,j)=>c>30?f[1][j*2+1]:null).filter(y=>y!==null);return Math.max(...y)-Math.min(...y)}).filter(isFinite).sort((a,b)=>a-b);
 const box=(a,r)=>{const c=[0];a.forEach(x=>c.push(c[c.length-1]+x));return a.map((_,i)=>{const l=Math.max(0,i-r),h=Math.min(a.length,i+r+1);return(c[h]-c[l])/(h-l)})};
 return{body:hs[Math.floor((hs.length-1)*.9)],t:v.map(f=>f[0]),x:box(box(v.map(f=>f[1][38]),15),15),y:box(box(v.map(f=>f[1][39]),30),30)}})();
function frameRect(t,w,h,ay=.45,fill=.52){const fit=Math.min(w/R.w,h/R.h),cover=Math.max(w/R.w,h/R.h),k=Math.max(cover,Math.min(h*fill/cam.body,w*.95/cam.body,fit*4)),i=clamp(search(cam.t,t),0,cam.t.length-1),j=Math.min(i+1,cam.t.length-1),u=j>i?clamp((t-cam.t[i])/(cam.t[j]-cam.t[i])):0;
 const o=(c,size,st,an)=>clamp(st*an-c*k,st-size,0);return{k,x:o(mix(cam.x[i],cam.x[j],u),R.w*k,w,.5),y:o(mix(cam.y[i],cam.y[j],u),R.h*k,h,ay)}}
function line(c,p,w,col){c.beginPath();p.forEach((q,i)=>i?c.lineTo(...q):c.moveTo(...q));c.lineWidth=w;c.strokeStyle=col;c.lineCap=c.lineJoin='round';c.stroke()}
function disc(c,x,y,r,col){c.beginPath();c.arc(x,y,r,0,TAU);c.fillStyle=col;c.fill()}
function text(c,s,x,y,px,col,al='left',max=999){c.font=F.replace('$',px);const w=c.measureText(s).width;if(w>max)c.font=F.replace('$',px*max/w);c.textAlign=al;c.fillStyle=col;c.fillText(s,x,y)}
function star(c,x,y,r,col){c.beginPath();for(let i=0;i<10;i++){const a=i*Math.PI/5-Math.PI/2,q=i%2?r*.45:r;c.lineTo(x+Math.cos(a)*q,y+Math.sin(a)*q)}c.closePath();c.fillStyle=col;c.fill()}
// solid pictogram of the dancer's real key pose, one scale for the whole routine
function icon(c,P,x,base,h,col){if(!P)return;const k=h/cam.body,ys=P.p.filter((_,j)=>P.c[j]>25).map(q=>q[1]),xs=P.p.filter((_,j)=>P.c[j]>25).map(q=>q[0]),mx=(Math.min(...xs)+Math.max(...xs))/2,by=Math.max(...ys),M=j=>[x+(P.p[j][0]-mx)*k,base+(P.p[j][1]-by)*k],w=h*.085;
 for(const [a,b] of BONES)if(a!==17&&a!==18&&a!==19)line(c,[M(a),M(b)],a>10?w*1.15:w,col);
 c.beginPath();[5,6,12,11].forEach((j,i)=>i?c.lineTo(...M(j)):c.moveTo(...M(j)));c.closePath();c.fillStyle=c.strokeStyle=col;c.lineWidth=w;c.lineJoin='round';c.fill();c.stroke();
 const a=M(17),n=M(18);disc(c,mix(a[0],n[0],.35),mix(a[1],n[1],.35),h*.085,col)}
