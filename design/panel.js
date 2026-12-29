// Video footage and the lit-room view, shared by mockups. Taken from the locked results.html.
const $=id=>document.getElementById(id),HEX=RGB.map(c=>`rgb(${c})`),GOLDC=`rgb(${GOLD})`;
moves.forEach(m=>m.P=pose(m.k));
// footage: one player per phone, each keeping its last good frame so scrubbing never flashes
function film(muted){const v=document.createElement('video');v.src='../ios/DanceApp/Samples/Solo%20routine.mp4';v.muted=true;v.playsInline=true;v.preload='auto';v.onerror=()=>$('err').style.display='block';const f=document.createElement('canvas');f.width=R.w;f.height=R.h;
 return{v,f,ok:false,t:0,grab(){if(v.readyState>1&&!v.seeking){f.getContext('2d').drawImage(v,0,0,R.w,R.h);this.ok=true;this.t=v.currentTime}}}}
// dancer in a lit room. o: E room level, show 0..1 full lights, ay/fill framing, plain for the small view
function panel(c,film,who,x,y,w,h,o){const t=film.t,mir=who==='me',P=pose(t),r=frameRect(t,w,h,o.ay,o.fill),M=q=>[r.x+q[0]*r.k,r.y+q[1]*r.k];
 c.save();c.beginPath();c.roundRect(x,y,w,h,o.rad||0);c.clip();c.translate(x,y);if(mir){c.translate(w,0);c.scale(-1,1)}
 if(film.ok)c.drawImage(film.f,r.x,r.y,R.w*r.k,R.h*r.k);
 if(!o.plain){const hip=P?M(P.p[19]):[w/2,h*.5],B0=cam.body*r.k,d=o.dim;
  let g=c.createRadialGradient(hip[0],hip[1]-B0*.03,B0*.38,hip[0],hip[1],B0*1.05);g.addColorStop(0,'rgba(22,9,52,0)');g.addColorStop(.45,`rgba(22,9,52,${d*.55})`);g.addColorStop(1,`rgba(22,9,52,${d})`);c.fillStyle=g;c.fillRect(0,0,w,h);
  c.save();c.globalCompositeOperation='screen';for(const lx of o.show?[.02,.98,.2,.8]:[.04,.96]){const L=lx<.5,al=(o.show||.8)*.27*(1+.25*o.pulse),sw=calm?0:Math.sin(o.beat*Math.PI/8+lx*9)*(o.show?34:20),tx=w*lx+(L?-1:1)*(o.show?-14:-10)+sw,col=L!==mir?PINK:BLUE;g=c.createLinearGradient(w*lx,0,tx,h*.7);g.addColorStop(0,`rgba(${col},${al*1.8})`);g.addColorStop(1,`rgba(${col},0)`);c.fillStyle=g;c.beginPath();c.moveTo(w*lx-4,-6);c.lineTo(w*lx+4,-6);c.lineTo(tx+52,h*.84);c.lineTo(tx-52,h*.84);c.fill()}c.restore();
  // warm white ribbons
  let amt=0;for(const m of moves)if(m.gold)amt=Math.max(amt,clamp((t-m.a)/.2)*clamp((m.b+.45-t)/.35));amt*=.6;
  if(amt>.02)for(const j of [9,10]){const p=[];for(let i=0;i<=32;i++){const Q=t-i*.013>0?pose(t-i*.013):null;if(!Q||Q.c[j]<30)break;p.push(M(Q.p[j]))}const n=p.length;if(n<4||Math.hypot(p[0][0]-p[n-1][0],p[0][1]-p[n-1][1])<8)continue;
   const U=[],V=[];p.forEach((q,i)=>{const a=p[Math.max(0,i-1)],b=p[Math.min(n-1,i+1)],dx=b[0]-a[0],dy=b[1]-a[1],l=Math.hypot(dx,dy)||1,f=3.75*w/W*(1-i/(n-1));U.push([q[0]-dy/l*f,q[1]+dx/l*f]);V.unshift([q[0]+dy/l*f,q[1]-dx/l*f])});
   g=c.createLinearGradient(...p[0],...p[n-1]);g.addColorStop(0,`rgba(255,250,242,${amt})`);g.addColorStop(1,'rgba(255,250,242,0)');c.save();c.shadowColor=`rgba(62,34,120,${amt*.7})`;c.shadowBlur=6*o.px;c.fillStyle=g;c.beginPath();U.concat(V).forEach((q,i)=>i?c.lineTo(...q):c.moveTo(...q));c.fill();c.restore()}}
 if(o.skel&&P){const lw=o.plain?2.5:w<250?3.5:5,cols=['#fff',`rgb(${BLUE})`,`rgb(${PINK})`];c.save();c.shadowColor='#160934';c.shadowBlur=o.plain?2:7;for(const [a,b,k] of BONES)if(Math.min(P.c[a],P.c[b])>25)line(c,[M(P.p[a]),M(P.p[b])],lw,cols[mir&&k?3-k:k]);c.shadowBlur=0;if(!o.plain)for(let j=5;j<17;j++)if(P.c[j]>25)disc(c,...M(P.p[j]),lw*.95,'#fff');c.restore()}
 c.restore()}
function beatAt(t){const i=clamp(search(R.beats,t),0,R.beats.length-2),f=clamp((t-R.beats[i])/(R.beats[i+1]-R.beats[i]));return{beat:i+f,pulse:calm?0:Math.exp(-f*5)}}
function prep(cv){const w=cv.clientWidth,p=Math.round(w*Math.min(2,devicePixelRatio||1));if(cv.width!==p){cv.width=p;cv.height=p*2}const c=cv.getContext('2d'),k=p/W;c.setTransform(k,0,0,k,0,0);return[c,k]}
function edges(c,h,k){for(const s of [0,1]){const g=c.createLinearGradient(s?W:0,0,s?W-60:60,0),q=s?BLUE:PINK;g.addColorStop(0,`rgba(${q},${k})`);g.addColorStop(1,`rgba(${q},0)`);c.fillStyle=g;c.fillRect(s?W-60:0,0,60,h)}}

