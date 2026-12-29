// The home-screen dancer: a small 3D body posed by where its hips, hands and feet are.
// Units: a standing body is about 175 tall. x = screen right, y = up, z = towards the viewer.
// A pose is 20 numbers:
//  hips x,y,z | yaw, twist, roll, pitch (degrees) | left hand xyz, right hand xyz (from the
//  middle of the shoulders) | left foot xyz, right foot xyz (floor) | nod
const V={add:(a,b,s=1)=>[a[0]+b[0]*s,a[1]+b[1]*s,a[2]+b[2]*s],sub:(a,b)=>[a[0]-b[0],a[1]-b[1],a[2]-b[2]],dot:(a,b)=>a[0]*b[0]+a[1]*b[1]+a[2]*b[2],len:a=>Math.hypot(...a),mul:(a,s)=>[a[0]*s,a[1]*s,a[2]*s]};
const rotY=(p,a)=>[p[0]*Math.cos(a)+p[2]*Math.sin(a),p[1],-p[0]*Math.sin(a)+p[2]*Math.cos(a)],rotX=(p,a)=>[p[0],p[1]*Math.cos(a)-p[2]*Math.sin(a),p[1]*Math.sin(a)+p[2]*Math.cos(a)],rotZ=(p,a)=>[p[0]*Math.cos(a)+p[1]*Math.sin(a),-p[0]*Math.sin(a)+p[1]*Math.cos(a),p[2]];
const flip3=p=>[-p[0],p[1],p[2],-p[3],-p[4],-p[5],p[6],-p[10],p[11],p[12],-p[7],p[8],p[9],-p[16],p[17],p[18],-p[13],p[14],p[15],p[19]];
const K=(hip,turn,lh,rh,lf,rf,nod=0)=>[...hip,...turn,...lh,...rh,...lf,...rf,nod],twice=k=>k.concat(k.map(flip3));
const FL=[-13,0,2],FR=[13,0,2];
// step: beats between poses. ease: 0 = even flow, 1 = settles on each pose. view: camera angle
const MOVES3=[
 {n:'Floss',step:.5,ease:.35,view:-18,k:[K([-10,-5,0],[6,-8,4,0],[14,-50,16],[50,-34,-6],FL,FR),K([10,-5,0],[-6,8,-4,0],[-50,-34,16],[-14,-50,-14],FL,FR),K([-10,-5,0],[6,-8,4,0],[14,-50,-14],[50,-34,16],FL,FR),K([10,-5,0],[-6,8,-4,0],[-50,-34,-6],[-14,-50,16],FL,FR)]},
 {n:'Running man',step:.5,ease:.3,view:52,k:twice([K([0,-3,2],[0,10,0,8],[-20,-12,30],[20,-36,4],[-9,0,-2],[9,32,20],4),K([0,-13,0],[0,-12,0,12],[-22,-34,6],[20,-12,32],[-9,0,-24],[9,0,24],8)])},
 {n:'Cabbage patch',step:.5,ease:0,view:24,k:[K([12,-12,0],[-8,-16,-5,8],[-32,-12,26],[-20,-12,30],FL,FR,4),K([0,-15,-7],[0,0,0,12],[-7,-8,44],[7,-8,44],FL,FR,8),K([-12,-12,0],[8,16,5,8],[20,-12,30],[32,-12,26],FL,FR,4),K([0,-7,6],[0,0,0,0],[-7,-22,20],[7,-22,20],FL,FR,-2)]},
 {n:'Jack',step:.5,ease:.2,view:-42,k:twice([K([-4,-15,-9],[-8,-10,-3,24],[-24,-20,24],[24,-16,28],[-15,0,2],[15,0,2],14),K([3,-4,8],[5,8,2,-9],[-32,-8,16],[32,-10,14],[-15,0,2],[15,0,2],-8)])},
 {n:'Milly rock',step:.5,ease:.1,view:20,k:twice([K([-8,-8,0],[8,22,-4,4],[-28,-38,12],[48,-8,14],[-15,0,2],[15,0,2]),K([-2,-5,0],[2,6,0,2],[-28,-36,14],[34,14,32],[-15,0,2],[15,0,2]),K([6,-7,0],[-6,-20,3,4],[-26,-36,12],[-4,2,38],[-15,0,2],[15,0,2],4),K([9,-10,0],[-8,-14,5,6],[-28,-38,10],[14,-34,28],[-15,0,2],[13,0,2],4)])},
 {n:'Loose legs',step:.5,ease:.25,view:-22,k:twice([K([-7,-11,0],[-14,16,-4,7],[-38,-14,20],[28,-30,12],[-9,0,0],[34,9,14]),K([2,-9,0],[12,-12,2,9],[-30,-30,8],[30,-16,24],[-11,0,-4],[-7,0,14],4)])},
 {n:'Roger rabbit',step:.5,ease:.25,view:32,k:twice([K([-3,-4,0],[-8,8,-2,2],[-44,2,10],[44,4,12],[-9,0,0],[24,24,12],-4),K([-1,-13,-3],[10,-8,2,14],[-20,-24,24],[20,-22,24],[-9,0,4],[-14,0,-16],8)])},
 {n:'Dougie',step:1,ease:.35,view:-28,k:twice([K([-10,-8,0],[10,14,-8,3],[-30,-36,10],[17,27,8],[-15,0,2],[15,0,2],2),K([-3,-5,0],[2,-4,-2,3],[-30,-34,12],[47,8,18],[-15,0,2],[15,0,2])])},
 {n:'Pas de bourree',step:.5,ease:.25,view:26,k:twice([K([-10,-8,0],[16,-8,-3,6],[-42,-18,8],[8,-30,26],[-8,0,2],[-20,0,-15]),K([-17,-5,0],[2,4,0,3],[-36,-24,14],[34,-24,14],[-29,0,3],[-16,0,-12]),K([-9,-9,0],[-14,10,3,6],[-10,-28,28],[42,-16,8],[-27,0,2],[-1,0,14]),K([3,-6,0],[0,0,0,3],[-34,-30,12],[34,-30,12],[-10,0,3],[15,0,3])])}];
for(const m of MOVES3)for(let i=0;i<13;i++){const avg=m.k.reduce((t,p)=>t+p[i],0)/m.k.length,g=i===1?1.25:i<3?1.35:i<7?1.45:1.18;m.k=m.k.map(p=>p.map((v,j)=>j===i?avg+(v-avg)*g:v))}
// position b beats into a move: hips lead, head and hands follow a touch behind
function pose3(m,b){const n=m.k.length,at=(lag,i,feet)=>{const x=(b-lag)/m.step,j=Math.floor(x),r=x-j,f=r-m.ease*Math.sin(TAU*r)/TAU,q=o=>m.k[(((j+o)%n)+n)%n][i];
  if(feet){const s=r*r*(3-2*r);return mix(q(0),q(1),s)}
  const a=q(-1),p=q(0),c=q(1),d=q(2);return .5*(2*p+(c-a)*f+(2*a-5*p+4*c-d)*f*f+(3*p-a-3*c+d)*f*f*f)};
 const o=[];for(let i=0;i<20;i++)o.push(i<7?at(0,i):i<13?at(.09,i):i<19?at(0,i,true):at(.12,i));
 // a stepping foot leaves the floor
 const x=b/m.step,j=Math.floor(x),r=x-j;for(const f of [13,16]){const p=m.k[((j%n)+n)%n],c=m.k[(((j+1)%n)+n)%n],d=Math.hypot(p[f]-c[f],p[f+2]-c[f+2]);o[f+1]+=Math.sin(Math.PI*r)*Math.min(7,d*.2)}
 // bounce: sink into every beat
 o[1]-=2.6*(1+Math.cos(TAU*b));o[19]+=2.5*Math.cos(TAU*(b-.1));return o}
function joint(a,t,l1,l2,pole){let v=V.sub(t,a),d=V.len(v)||1e-3;const u=V.mul(v,1/d);d=Math.min(d,(l1+l2)*.995);const s=(l1*l1-l2*l2+d*d)/(2*d),h=Math.sqrt(Math.max(0,l1*l1-s*s));let p=V.add(pole,u,-V.dot(pole,u));p=V.mul(p,1/(V.len(p)||1));return[a,V.add(V.add(a,u,s),p,h),V.add(a,u,d)]}
function body3(o){const g=Math.PI/180,yaw=o[3]*g,tw=(o[3]+o[4])*g,hip=[o[0],85+o[1],o[2]],up=p=>rotY(rotX(rotZ(p,o[5]*g),o[6]*g),tw),chest=V.add(hip,up([0,50,0])),H=s=>V.add(hip,rotY([s*9,0,0],yaw)),S=s=>V.add(chest,up([s*18,0,0])),
 hand=(i,s)=>joint(S(s),V.add(chest,rotY([o[i],o[i+1],o[i+2]],tw)),30,29,rotY([s*.75,-.6,-.55],tw)),
 leg=(i,s)=>{const f=[o[i],o[i+1]+5,o[i+2]],L=joint(H(s),f,43,42,rotY([s*.35,0,1],yaw)),lift=clamp(o[i+1]/20);L.push(V.add(L[2],rotY([s*4,-3-8*lift,13],yaw)));return L};
 const neck=V.add(chest,up([0,7,0])),head=V.add(neck,rotY(rotX([0,20,2],(o[6]*.5+o[19])*g),tw*.6));
 return{hip,chest,neck,head,H:[H(-1),H(1)],S:[S(-1),S(1)],arms:[hand(7,-1),hand(10,1)],legs:[leg(13,-1),leg(16,1)]}}
// a limb segment as three simple shapes: two round ends and the piece between
function taper(a,ra,b,rb){const dx=b[0]-a[0],dy=b[1]-a[1],l=Math.hypot(dx,dy)||1,nx=-dy/l,ny=dx/l,ring=(q,r)=>c=>c.arc(q[0],q[1],r,0,TAU);
 return[ring(a,ra),ring(b,rb),c=>{c.moveTo(a[0]+nx*ra,a[1]+ny*ra);c.lineTo(b[0]+nx*rb,b[1]+ny*rb);c.lineTo(b[0]-nx*rb,b[1]-ny*rb);c.lineTo(a[0]-nx*ra,a[1]-ny*ra);c.closePath()}]}
// draw at floor point x,y. cam: camera angle in degrees
function dancer3(c,o,x,y,s,cam){const B=body3(o),a=cam*Math.PI/180,pr=p=>{const q=rotY(p,a),k=560/(560-q[2]);return[x+q[0]*k*s,y-(q[1]*k-q[2]*.1)*s,q[2],k*s]};
 const chain=(ps,rs)=>{const q=ps.map(pr);return{z:q.reduce((t,v)=>t+v[2],0)/q.length,shapes:q.slice(1).flatMap((v,i)=>taper(q[i],rs[i]*q[i][3],v,rs[i+1]*v[3]))}};
 const t=[...B.S,B.H[1],B.H[0]].map(pr),n=pr(B.neck),p=pr(B.hip),ch=pr(B.chest),h=pr(B.head);
 const parts=[...B.legs.map(l=>chain(l,[9.5,7.5,5.5,4.5])),...B.arms.map(l=>chain(l,[7,5.8,5.2])),
  {z:(ch[2]+p[2])/2,shapes:[...taper(t[0],7.5*s,t[1],7.5*s),...taper(t[1],7.5*s,t[2],8.5*s),...taper(t[2],8.5*s,t[3],8.5*s),...taper(t[3],8.5*s,t[0],7.5*s),...taper(ch,14*s,p,12*s),...taper(ch,6*s,n,6*s),c=>{t.forEach((q,i)=>i?c.lineTo(q[0],q[1]):c.moveTo(q[0],q[1]));c.closePath()}]},{z:h[2]+3,shapes:[c=>c.ellipse(h[0],h[1],13*h[3],15*h[3],0,0,TAU)]}].sort((u,v)=>u.z-v.z);
 // nearer parts are brighter, and each has a thin dark edge, so crossed limbs stay readable
 for(const q of parts){const f=clamp((q.z+26)/46),m=(u,v)=>Math.round(mix(u,v,f)),each=go=>{for(const d of q.shapes){c.beginPath();d(c);go()}};
  c.lineJoin='round';c.lineWidth=2.2*s;c.strokeStyle=`rgb(${m(150,196)},${m(122,172)},${m(186,186)})`;each(()=>c.stroke());
  // fill plus a hairline of the same colour, so no seams show between shapes
  c.fillStyle=c.strokeStyle=`rgb(${m(196,255)},${m(170,240)},${m(214,207)})`;c.lineWidth=.5*s;each(()=>{c.fill();c.stroke()})}}
