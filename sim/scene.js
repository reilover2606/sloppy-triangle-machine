// Writes the simulator page's field of rocks as triangles for the test bench.
// The rocks, their placement and the camera are the page's own code. Colors are
// worked out at each corner, without the page's fine surface texture.
// Usage: node scene.js out.bin [--textured] [--uv] [--size=N] [--crowd=N] [--levels=N]
// --size=N     N times as wide and as high as the page's 360x240
// --crowd=N    about N*N times as many rocks, each a Nth of the size, on the same ground
// --levels=N   mesh versions per rock (4 on the page); each has 4 times the triangles
// --textured writes {x, y, depth, light, fog, texture strength, rock position}
// per corner instead of a color, for a shader that works the texture out itself.
const opt=(n,d)=>Number((process.argv.find(a=>a.startsWith('--'+n+'='))||'='+d).split('=')[1]);
const SIZE=opt('size',1),CROWD=opt('crowd',1),LEVELS=opt('levels',4);
const W=Math.round(360*SIZE),H=Math.round(240*SIZE),FOC=330*SIZE,HOR=78*SIZE,CAMY=2.1;
// --uv         adds each corner's place on a 1024x1024 texture, for the machine's own textures
const hsh=(x,y,z)=>{let n=Math.imul(x,374761393)^Math.imul(y,668265263)^Math.imul(z,2147483647-1274126177);n=Math.imul(n^n>>>13,1274126177);return((n^n>>>16)>>>0)/4294967295};
const noise=(x,y,z)=>{const X=Math.floor(x),Y=Math.floor(y),Z=Math.floor(z);x-=X;y-=Y;z-=Z;x*=x*(3-2*x);y*=y*(3-2*y);z*=z*(3-2*z);
 const L=(a,b,t)=>a+(b-a)*t,f=k=>L(L(hsh(X,Y,Z+k),hsh(X+1,Y,Z+k),x),L(hsh(X,Y+1,Z+k),hsh(X+1,Y+1,Z+k),x),y);return L(f(0),f(1),z)};
function rock(s){
 const t=(1+Math.sqrt(5))/2,V=[],mid=new Map(),nrm=p=>{const l=Math.hypot(...p);return p.map(x=>x/l)};
 for(const p of[[-1,t,0],[1,t,0],[-1,-t,0],[1,-t,0],[0,-1,t],[0,1,t],[0,-1,-t],[0,1,-t],[t,0,-1],[t,0,1],[-t,0,-1],[-t,0,1]])V.push(nrm(p));
 const F=[[[0,11,5],[0,5,1],[0,1,7],[0,7,10],[0,10,11],[1,5,9],[5,11,4],[11,10,2],[10,7,6],[7,1,8],[3,9,4],[3,4,2],[3,2,6],[3,6,8],[3,8,9],[4,9,5],[2,4,11],[6,2,10],[8,6,7],[9,8,1]]],par=[];
 for(let l=1;l<LEVELS;l++){const m=(i,j)=>{const k=i<j?i+'_'+j:j+'_'+i;if(!mid.has(k)){mid.set(k,V.length);par[V.length]=[i,j,l];V.push(nrm(V[i].map((x,q)=>x+V[j][q])))}return mid.get(k)};
  F.push(F[l-1].flatMap(([a,b,c])=>{const d=m(a,b),e=m(b,c),f=m(c,a);return[[a,d,f],[b,e,d],[c,f,e],[d,e,f]]}))}
 const P=V.map(([x,y,z])=>{const r=.72+.62*noise(x*1.3+s*9,y*1.3+5,z*1.3+s)+.2*noise(x*3.2+s,y*3.2+s*3,z*3.2);return[x*1.15*r,Math.max(-.35,y*.85*r)+.35,z*r]});
 const step=Array(LEVELS).fill(0);for(let i=12;i<P.length;i++){const[a,b,l]=par[i];step[l]=Math.max(step[l],Math.hypot(...P[i].map((x,q)=>x-(P[a][q]+P[b][q])/2)))}
 const err=step.slice(1).map((_,i)=>step.slice(i+1).reduce((a,b)=>a+b));
 const N=P.map(()=>[0,0,0]);for(const[a,b,c]of F[LEVELS-1]){const u=P[b].map((x,q)=>x-P[a][q]),v=P[c].map((x,q)=>x-P[a][q]),n=[u[1]*v[2]-u[2]*v[1],u[2]*v[0]-u[0]*v[2],u[0]*v[1]-u[1]*v[0]];for(const i of[a,b,c])for(let q=0;q<3;q++)N[i][q]+=n[q]}
 return{P,N:N.map(nrm),F,err};
}
const kinds=[rock(1),rock(2),rock(5)],scene=[];
{let seed=7;const R=()=>(seed=Math.imul(seed,48271)%2147483647,(seed>>>0)%1000/1000);
 for(let r=0;r<8*CROWD;r++){const z=5.2*1.36**(r/CROWD),n=CROWD*3+r;for(let i=0;i<n;i++){const s=(.62+.5*R())/CROWD;scene.push({k:kinds[(i+r)%3],z:z+(R()-.5)*z*.18/CROWD,x:((i+.5)/n-.5)*z*1.25+(R()-.5)*z*.1/CROWD,s,a:R()*6.28})}}}
const LX=-.5,LY=.72,LZ=-.48;
// Millions of numbers: too many for an ordinary array.
let data=new Float32Array(1<<20),used=0;
const out={push(...v){if(used+v.length>data.length){const d=new Float32Array(data.length*2);d.set(data);data=d}data.set(v,used);used+=v.length}};
const textured=process.argv.includes('--textured');
const uv=process.argv.includes('--uv');
// Which way a texture is laid on a face goes by the first version's 20 faces, so
// that every version of a rock wears it the same way.
const sides=o=>o.F[0].map(f=>{const s=[0,1,2].map(q=>Math.abs(o.P[f[0]][q]+o.P[f[1]][q]+o.P[f[2]][q]));return s.indexOf(Math.max(...s))});
let count=0;
for(const o of[...scene].sort((a,b)=>a.z-b.z)){
 const ppu=FOC/o.z*o.s;if(Math.abs(o.x)*FOC/o.z>W/2+2.2*ppu)continue;
 count++;
 const c=Math.cos(o.a),s=Math.sin(o.a),{P,N,F,err}=o.k;
 const V=P.map(([a,b,d],i)=>{const z=o.z+(c*d-s*a)*o.s,[nx,ny,nz]=N[i];
  const v=.2+.95*Math.max(0,(c*nx+s*nz)*LX+ny*LY+(c*nz-s*nx)*LZ),fog=Math.min(.5,Math.max(0,(o.z-8)/90));
  const at=[W/2+FOC*(o.x+(c*a+s*d)*o.s)/z,HOR+FOC*(CAMY-b*o.s)/z,3/z];
  if(textured)return[...at,v,fog,.55*Math.min(1,ppu/26),a,b,d];
  return[...at,(34+165*v)*(1-fog)+236*fog,(18+100*v)*(1-fog)+160*fog,(46+122*v)*(1-fog)+84*fog]});
 out.push(...err,FOC*o.s,o.z);
 const side=sides(o.k),at=1024+count*379%1000,av=1024+count*617%1000;
 for(const f of F){out.push(f.length);f.forEach(([i,j,k],n)=>{const d=side[Math.floor(n/(f.length/20))];for(const q of[i,k,j]){out.push(...V[q]);if(uv)out.push(at+512*P[q][(d+1)%3],av+512*P[q][(d+2)%3])}})}   // k before j: y points down
}
const back=[];
for(let y=0;y<H;y++)for(let x=0;x<W;x++){let r,g,b;
 if(y<HOR){const t=y/HOR;r=246+6*t;g=189+16*t;b=59+60*t}
 else{const z=FOC*CAMY/(y+.5-HOR),t=Math.min(1,z/45),X=(x+.5-W/2)*z/FOC;let sh=1;
  for(const q of scene){const dx=(X-q.x-.35*q.s)/(1.45*q.s),dz=(z-q.z-.2*q.s)/(1.2*q.s),d=dx*dx+dz*dz;if(d<1)sh=Math.min(sh,.5+.5*d)}
  r=(206+44*t)*sh;g=(128+74*t)*sh;b=(62+54*t)*(.4+.6*sh)}
 back.push(r,g,b)}
require('fs').writeFileSync(process.argv[2],(()=>{const head=Float32Array.from([[W,H],back,[count]].flat());return Buffer.concat([Buffer.from(head.buffer),Buffer.from(data.buffer,0,used*4)])})());
