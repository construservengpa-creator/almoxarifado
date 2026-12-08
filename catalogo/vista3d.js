/* Vista 3D esquemática da UACF 17 P-1 (módulos da Máquina Básica, grupo 01.01.03).
   Geometria simplificada: o PDF só traz imagens 2D, então os volumes são representativos. */
(function(){
const MODS1=[
 {id:'chassi',pos:'1',g:'01.02.01',ex:[0,-2.6,0]},
 {id:'dos1',pos:'3',g:'21.02.01',ex:[-1.2,3.2,0]},
 {id:'dos2',pos:'3',g:'21.02.01',ex:[0,3.6,0]},
 {id:'dos3',pos:'4',g:'21.02.02',ex:[1.2,3.2,0]},
 {id:'vib',pos:'2',g:null,ex:[0,1.2,-2.6]},
 {id:'secador',pos:'6',g:'35.01.01',ex:[0,2.4,3.2]},
 {id:'roletes',pos:'5',g:'35.07.01',ex:[0,-1.4,3.6]},
 {id:'aspir',pos:'7',g:'35.04.01',ex:[-2.6,1.8,0]},
 {id:'comb',pos:'8',g:'35.03.01',ex:[-2.2,-0.6,3.4]},
 {id:'misturador',pos:'9',g:'22.02.01',ex:[0,-1.6,3.6]},
 {id:'duto',pos:'10',g:'37.04.01',ex:[0,3.2,0]},
 {id:'filtro',pos:'11',g:'37.03.01',ex:[3.6,1.2,0]},
 {id:'tomadas',pos:'13',g:null,ex:[1.2,0,-2.8]},
 {id:'cabine',pos:'14',g:'02.01.01',ex:[0,0.6,3.8]},
 {id:'pneu',pos:'15',g:null,ex:[0,-1,-3.4]}
];
const MODS2=[
 {id:'chassi',pos:'1',g:'01.02.02',ex:[0,-2.6,0]},
 {id:'chassid',pos:'2',g:'01.02.03',ex:[0,-2.6,0]},
 {id:'vib',pos:'3',g:null,ex:[0,1.2,-2.6]},
 {id:'dos1',pos:'4',g:'21.02.01',ex:[-1.6,3.0,0]},
 {id:'dos2',pos:'4',g:'21.02.01',ex:[-.5,3.5,0]},
 {id:'dos3',pos:'4',g:'21.02.01',ex:[.5,3.5,0]},
 {id:'dos4',pos:'4',g:'21.02.01',ex:[1.6,3.0,0]},
 {id:'secador',pos:'6',g:'35.01.01',ex:[0,2.4,3.2]},
 {id:'roletes',pos:'5',g:'35.07.01',ex:[0,-1.4,3.6]},
 {id:'aspir',pos:'7',g:'35.04.01',ex:[-1.6,2.4,0]},
 {id:'comb',pos:'8',g:'35.03.01',ex:[-2.2,-0.6,3.4]},
 {id:'misturador',pos:'9',g:'22.02.01',ex:[0,-1.6,3.6]},
 {id:'duto',pos:'10',g:'37.04.01',ex:[0,3.2,0]},
 {id:'filtro',pos:'11',g:'37.03.01',ex:[3.6,1.2,0]},
 {id:'tomadas',pos:'13',g:null,ex:[1.2,0,-2.8]},
 {id:'cabine',pos:'14',g:'02.01.02',ex:[0,0.6,3.8]},
 {id:'pneu',pos:'15',g:null,ex:[0,-1,-3.4]}
];
function build(T,P2){
  const steel=c=>new T.MeshStandardMaterial({color:c,metalness:.35,roughness:.55});
  const M={dark:steel(0x5b6168),mid:steel(0x8d939a),light:steel(0xb9bec4),glass:new T.MeshStandardMaterial({color:0x9fc3d8,metalness:.1,roughness:.1,transparent:true,opacity:.75}),black:steel(0x26292d)};
  const box=(w,h,d,m,x,y,z)=>{const o=new T.Mesh(new T.BoxGeometry(w,h,d),m);o.position.set(x,y,z);return o};
  const cyl=(r1,r2,h,m,seg=24)=>new T.Mesh(new T.CylinderGeometry(r1,r2,h,seg),m);
  const G={};const grp=id=>(G[id]=new T.Group());
  // 1 chassi
  {const g=grp('chassi');
   const x0=P2?-4.6:-10,x1=9;
   for(const z of[-1.05,1.05])g.add(box(x1-x0,.35,.22,M.dark,(x0+x1)/2,1.0,z));
   for(let x=x0+.5;x<=x1-.5;x+=1.5)g.add(box(.18,.25,2.1,M.dark,x,1.0,0));
   for(const x of[4.6,5.9,7.2])for(const z of[-1.2,1.2]){const w=cyl(.55,.55,.38,M.black,28);w.rotation.x=Math.PI/2;w.position.set(x,.55,z);g.add(w);const h=cyl(.28,.28,.4,M.light,16);h.rotation.x=Math.PI/2;h.position.set(x,.55,z);g.add(h)}
   const lx=P2?-3.6:-7.6;for(const z of[-.9,.9]){g.add(box(.14,.9,.14,M.dark,lx,.45,z));g.add(box(.5,.06,.5,M.dark,lx,.03,z))}
   g.add(box(1.2,.18,.6,M.dark,x0-.1,1.25,0));}
  if(P2){// 2 chassi do dosador (carreta separada) + correia coletora
   const g=grp('chassid');for(const z of[-1.05,1.05])g.add(box(13,.35,.22,M.dark,-14,1.1,z));for(let x=-20;x<=-8;x+=1.5)g.add(box(.18,.25,2.1,M.dark,x,1.1,0));
   for(const x of[-19.5,-17,-14.5,-12])for(const z of[-1.1,1.1]){g.add(box(.16,1.1,.16,M.dark,x,.55,z));g.add(box(.45,.06,.45,M.dark,x,.03,z))}
   for(const z of[-1.2,1.2]){const w=cyl(.55,.55,.38,M.black,28);w.rotation.x=Math.PI/2;w.position.set(-8.6,.55,z);g.add(w);const h=cyl(.28,.28,.4,M.light,16);h.rotation.x=Math.PI/2;h.position.set(-8.6,.55,z);g.add(h)}
   g.add(box(13,.22,.9,M.black,-14,1.55,0));const c=box(5.4,.22,.9,M.black,0,0,0);c.position.set(-5.6,2.3,0);c.rotation.z=.3;g.add(c);g.add(box(1.0,.18,.6,M.dark,-7.4,1.25,0))}
  // 3/4 dosadores
  const bin=(id,x)=>{const g=grp(id);const f=cyl(1.55,.6,1.8,M.mid,4);f.rotation.y=Math.PI/4;f.scale.set(1.15,1,1.1);f.position.set(x,4.0,0);g.add(f);
   g.add(box(2.6,.12,2.6,M.dark,x,4.95,0));const grid=box(2.3,.04,2.3,M.light,x,4.92,0);g.add(grid);
   g.add(box(1.0,.5,.8,M.dark,x,2.85,0));g.add(box(2.6,.3,1.3,M.black,x,2.4,0));return g};
  if(P2){bin('dos1',-18.6);bin('dos2',-16.1);bin('dos3',-13.6);bin('dos4',-11.1);for(const id of['dos1','dos2','dos3','dos4'])G[id].position.y=0,G[id].children.forEach(o=>o.position.y+=.6)}
  else{bin('dos1',-8.4);bin('dos2',-5.9);bin('dos3',-3.4)}
  // 2 vibrador
  {const g=grp('vib'),vx=P2?-16.1:-5.9,vy=P2?4.5:3.9;g.add(box(.5,.4,.3,M.black,vx,vy,-1.55));const m=cyl(.16,.16,.5,M.dark);m.rotation.z=Math.PI/2;m.position.set(vx,vy,-1.78);g.add(m)}
  // 6 secador (tambor inclinado)
  {const g=grp('secador');const d=new T.Group();
   const t=cyl(1.15,1.15,7.4,M.mid,40);t.rotation.z=Math.PI/2;d.add(t);
   for(const x of[-2.4,2.4]){const r=new T.Mesh(new T.TorusGeometry(1.2,.12,10,40),M.dark);r.rotation.y=Math.PI/2;r.position.x=x;d.add(r)}
   const c=new T.Mesh(new T.TorusGeometry(1.22,.07,8,40),M.dark);c.rotation.y=Math.PI/2;d.add(c);
   d.position.set(.4,2.75,0);d.rotation.z=-.04;g.add(d)}
  // 5 roletes
  {const g=grp('roletes');for(const x of[-2.0,2.8])for(const z of[-.75,.75]){const r=cyl(.28,.28,.32,M.black,20);r.rotation.z=Math.PI/2;r.position.set(x,1.42,z);g.add(r);g.add(box(.5,.3,.3,M.dark,x,1.2,z))}}
  // 7 câmara de aspiração (topo, lado dos dosadores)
  {const g=grp('aspir');g.add(box(1.0,2.0,2.4,M.light,-3.6,3.3,0));const h=cyl(.45,.45,.9,M.light);h.position.set(-3.6,4.7,0);g.add(h)}
  // 8 câmara de combustão + queimador
  {const g=grp('comb');g.add(box(.9,1.5,1.6,M.dark,-3.55,2.2,1.6));const b=cyl(.38,.38,1.4,M.mid);b.rotation.x=Math.PI/2;b.position.set(-3.55,2.2,2.9);g.add(b);g.add(box(.6,.6,.6,M.black,-3.55,2.2,3.7))}
  // 9 misturador + elevador
  {const g=grp('misturador');g.add(box(2.0,1.0,1.3,M.dark,4.4,1.8,1.1));
   const e=box(.8,6.8,.9,M.mid,0,0,0);e.position.set(6.6,4.5,1.6);e.rotation.z=-.55;g.add(e);g.add(box(1.0,1.0,1.1,M.dark,8.4,7.4,1.6))}
  // 10 tubulação de ar (sobre o tambor até o filtro)
  {const g=grp('duto');const p=cyl(.42,.42,9.0,M.light,24);p.rotation.z=Math.PI/2;p.position.set(.9,5.1,0);g.add(p);const k=cyl(.42,.42,.8,M.light);k.position.set(-3.6,4.9,0);g.add(k)}
  // 11 filtro de mangas
  {const g=grp('filtro');g.add(box(4.0,4.2,2.6,M.mid,7.2,3.6,0));for(let i=0;i<6;i++)g.add(box(.05,4.2,2.62,M.dark,5.5+i*.68,3.6,0));
   g.add(box(4.2,.12,2.8,M.dark,7.2,5.75,0));for(const z of[-1.35,1.35])g.add(box(4.2,.05,.05,M.light,7.2,6.55,z));for(let x=5.2;x<=9.2;x+=1)for(const z of[-1.35,1.35])g.add(box(.05,.8,.05,M.light,x,6.15,z));
   const s=cyl(.35,.35,1.8,M.dark);s.position.set(5.6,6.7,-.6);g.add(s);const f=cyl(.6,.2,1,M.dark,4);f.position.set(7.2,1.0,0);g.add(f)}
  // 13 proteção das tomadas
  {const g=grp('tomadas');g.add(box(.7,.6,.25,M.black,6.2,2.2,-1.45))}
  // 14 cabine de comando
  {const g=grp('cabine');if(P2)g.position.set(0,0,0);g.add(box(2.0,2.2,1.6,M.light,-1.6,2.45,2.25));g.add(box(1.4,.9,.04,M.glass,-1.6,2.85,3.06));g.add(box(.04,.9,1.0,M.glass,-2.61,2.85,2.25));g.add(box(2.2,.1,1.8,M.dark,-1.6,3.6,2.25));
   for(let i=0;i<5;i++)g.add(box(.5,.06,.25,M.dark,-.4+i*.0,1.25-i*.22,3.2+i*.25));
   if(P2)g.children.forEach(o=>{o.position.x+=-8.4;o.position.y+=.1})}
  // 15 sistema pneumático (compressor)
  {const g=grp('pneu');const t=cyl(.3,.3,1.2,M.dark);t.rotation.z=Math.PI/2;t.position.set(1.6,1.5,-1.55);g.add(t);g.add(box(.5,.45,.45,M.black,.8,1.5,-1.55))}
  return G;
}
window.Vista3D={mount(el,api,model){const P2=model==='P2',MODS=P2?MODS2:MODS1;
  const T=window.THREE;if(!T||!T.OrbitControls&&!window.THREE.OrbitControls){el.innerHTML='<div class="empty">Não foi possível carregar o 3D.</div>';return}
  const R=new T.WebGLRenderer({antialias:true,alpha:true});R.setPixelRatio(Math.min(2,devicePixelRatio));el.appendChild(R.domElement);
  const S=new T.Scene();const cam=new T.PerspectiveCamera(38,1,.1,200);cam.position.set(-9,11,18);const CX=P2?-5:0,SC=P2?1.45:1;
  S.add(new T.HemisphereLight(0xffffff,0x6a6f75,.85));const dl=new T.DirectionalLight(0xffffff,.9);dl.position.set(-8,14,10);S.add(dl);const dl2=new T.DirectionalLight(0xffffff,.35);dl2.position.set(10,6,-8);S.add(dl2);
  const grid=new T.GridHelper(40,40,0xbfc4c9,0xdde0e3);grid.material.transparent=true;grid.material.opacity=.5;S.add(grid);
  const ctl=new T.OrbitControls(cam,R.domElement);ctl.target.set(CX,2.6,0);ctl.enableDamping=true;ctl.maxPolarAngle=Math.PI*.49;ctl.minDistance=6;ctl.maxDistance=P2?65:45;
  const G=build(T,P2);const items=[];
  for(const m of MODS){const g=G[m.id];S.add(g);
    g.traverse(o=>{if(o.isMesh){o.material=o.material.clone();o.userData.base=o.material.color.getHex();o.userData.mod=m.id}});
    const bb=new T.Box3().setFromObject(g);const c=bb.getCenter(new T.Vector3());
    const ghost=new T.Group();g.traverse(o=>{if(o.isMesh){const e=new T.LineSegments(new T.EdgesGeometry(o.geometry,30),new T.LineBasicMaterial({color:0xe8590c,transparent:true,opacity:.9}));o.updateWorldMatrix(true,false);e.applyMatrix4(o.matrixWorld);ghost.add(e)}});ghost.visible=false;S.add(ghost);
    const lg=new T.BufferGeometry().setFromPoints([c.clone(),c.clone()]);const line=new T.Line(lg,new T.LineDashedMaterial({color:0xe8590c,dashSize:.3,gapSize:.2}));line.visible=false;S.add(line);
    const tag=document.createElement('button');tag.type='button';tag.className='tag3';tag.textContent=m.pos;tag.title='Posição '+m.pos;tag.onclick=e=>{e.stopPropagation();select(m.id)};el.appendChild(tag);
    items.push({m,g,c,ghost,line,tag,t:0,goal:0});}
  let sel=null,all=false,touched=false;const ray=new T.Raycaster(),mv=new T.Vector2();
  function paint(){for(const it of items){const on=sel===it.m.id,dim=sel&&!on;it.goal=(all||on)?1:0;
    it.g.traverse(o=>{if(o.isMesh){o.material.transparent=dim;o.material.opacity=dim?.22:1;o.material.depthWrite=!dim;o.material.color.setHex(on?0xe8590c:o.userData.base);o.material.emissive&&o.material.emissive.setHex(on?0x3a1200:0)}});
    it.ghost.visible=on;it.line.visible=on||(all&&!sel);it.tag.classList.toggle('on',on);it.tag.style.display=(all||on||!sel)?'':'none'}}
  function select(id){sel=sel===id?null:id;paint();api.onSelect(sel?items.find(i=>i.m.id===sel).m:null)}
  this.select=select;this.explode=v=>{all=v;paint()};this.clear=()=>{sel=null;paint();api.onSelect(null)};
  let down=null;R.domElement.addEventListener('pointerdown',e=>down=[e.clientX,e.clientY]);
  R.domElement.addEventListener('pointerup',e=>{if(!down||Math.hypot(e.clientX-down[0],e.clientY-down[1])>6)return;const r=R.domElement.getBoundingClientRect();mv.set((e.clientX-r.left)/r.width*2-1,-(e.clientY-r.top)/r.height*2+1);ray.setFromCamera(mv,cam);
    const hit=ray.intersectObjects(items.map(i=>i.g),true).find(h=>!(sel&&h.object.material.opacity<1));if(hit)select(hit.object.userData.mod);else if(sel)select(sel)});
  const ro=new ResizeObserver(()=>{const w=el.clientWidth,h=el.clientHeight;R.setSize(w,h,false);R.domElement.style.width=w+'px';R.domElement.style.height=h+'px';cam.aspect=w/h;cam.updateProjectionMatrix();if(!touched){let k=w/h<1?2.1:w/h<1.4?1.4:1;k=w/h<1?(P2?2.4:2.1):k*SC;cam.position.set(CX-9*k,11*k,18*k)}});ctl.addEventListener('start',()=>touched=true);ro.observe(el);
  const v=new T.Vector3();const reduce=matchMedia('(prefers-reduced-motion:reduce)').matches;
  (function loop(){if(!el.isConnected){ro.disconnect();R.dispose();return}requestAnimationFrame(loop);
    for(const it of items){it.t+=reduce?(it.goal-it.t):(it.goal-it.t)*.12;const [x,y,z]=it.m.ex;it.g.position.set(x*it.t,y*it.t,z*it.t);
      const p=it.line.geometry.attributes.position;p.setXYZ(1,it.c.x+x*it.t,it.c.y+y*it.t,it.c.z+z*it.t);p.needsUpdate=true;it.line.computeLineDistances();
      v.set(it.c.x+x*it.t,it.c.y+y*it.t,it.c.z+z*it.t).project(cam);it.tag.style.transform=`translate(${(v.x+1)/2*el.clientWidth}px,${(1-v.y)/2*el.clientHeight}px) translate(-50%,-50%)`;}
    ctl.update();R.render(S,cam)})();
  paint();return this;
}};
})();
