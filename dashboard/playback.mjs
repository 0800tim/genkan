// Playback: one camera's recorded clips, laid out like the Tapo app's
// playback screen and the review screens of open-source camera hubs (Frigate,
// Home Assistant): a player at the top, a day picker, a 24-hour timeline with
// each clip marked and coloured by what the camera saw, and the day's clips
// as thumbnails. Tim, 2026-11-17: "make the interface a lot like the Tapo app
// and other common apps that do this".
//
// GET /cameras/<id>/recordings[?day=YYYYMMDD&clip=YYYYMMDD-HHMMSS]. The clips
// themselves come from /cameras/<id>/rec/<clip>.mp4 and .jpg (recorder.mjs);
// deleting one is a POST to /api/camera (behind the dashboard's token).
import { cameraList, switcher } from "./cameras.mjs";
import { listRecordings, recordingDays, recorderStatus, cloudReady } from "./recorder.mjs";

const DEMO = process.env.GENKAN_DEMO === "1";
const esc = s => String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const KIND = w => /person/.test(w) ? "person" : /pet/.test(w) ? "pet" : /vehicle/.test(w) ? "vehicle" : "motion";
const dayLabel = d => {
  const t = new Date(+d.slice(0, 4), d.slice(4, 6) - 1, +d.slice(6, 8)), now = new Date();
  const k = x => x.getFullYear() * 10000 + (x.getMonth() + 1) * 100 + x.getDate();
  const y = new Date(now); y.setDate(now.getDate() - 1);
  return k(t) === k(now) ? "Today" : k(t) === k(y) ? "Yesterday"
    : t.toLocaleDateString("en-NZ", { weekday: "short", day: "numeric", month: "short" });
};

const CSS = `<style>
.pb{--person:#f59e0b;--pet:#22c55e;--vehicle:#a855f7;--motion:#3b82f6}
.pbplayer{position:relative;background:#000;border-radius:14px;overflow:hidden;aspect-ratio:16/9;max-height:62vh;margin:0 auto}
.pbplayer video{width:100%;height:100%;display:block;object-fit:contain;background:#000}
.pbplayer .pbov{position:absolute;left:10px;top:10px;display:flex;gap:6px;align-items:center;pointer-events:none}
.pbplayer .pbov span{background:rgba(0,0,0,.55);color:#fff;border-radius:8px;padding:3px 8px;font-size:14px}
.pbplayer .pbempty{position:absolute;inset:0;display:flex;align-items:center;justify-content:center;color:#ccc;text-align:center;padding:16px}
.pbctl{display:flex;flex-wrap:wrap;gap:6px;align-items:center;justify-content:center;margin:10px 0 4px}
.pbctl button,.pbctl a{min-width:44px;min-height:44px;border-radius:12px;display:inline-flex;align-items:center;justify-content:center;gap:4px;
  border:1px solid var(--line);background:var(--surface);color:var(--ink);font-size:14px;text-decoration:none;padding:0 10px}
.pbctl svg{width:22px;height:22px;fill:currentColor}
.pbctl .pbplay{min-width:56px;background:var(--accent,#3b82f6);color:#fff;border-color:transparent}
.pbctl .pbdel{color:#e5484d}
.pbctl label{display:inline-flex;align-items:center;gap:6px;min-height:44px;padding:0 8px;font-size:14px}
.pbctl label input{width:22px;height:22px}
.pbdays{display:flex;gap:8px;overflow-x:auto;padding:4px 0 8px;scrollbar-width:thin}
.pbdays a{flex:none;min-height:44px;display:inline-flex;align-items:center;gap:6px;padding:0 14px;border-radius:22px;border:1px solid var(--line);
  color:var(--ink);text-decoration:none;background:var(--surface);font-size:14px}
.pbdays a[aria-current="page"]{background:var(--ink);color:var(--bg,#111);border-color:var(--ink)}
.pbdays a small{opacity:.7}
.pbtlwrap{overflow-x:auto;padding-bottom:4px;border-radius:10px}
.pbtl{position:relative;height:56px;min-width:100%;background:var(--surface);border:1px solid var(--line);border-radius:10px;cursor:pointer;touch-action:pan-x}
.pbtl .h{position:absolute;top:0;bottom:0;border-left:1px solid var(--line);font-size:11px;color:var(--ink-muted);padding-left:3px;pointer-events:none}
.pbtl .b{position:absolute;top:20px;height:24px;min-width:4px;border-radius:4px;opacity:.9;pointer-events:none}
.pbtl .b.person{background:var(--person)}.pbtl .b.pet{background:var(--pet)}.pbtl .b.vehicle{background:var(--vehicle)}.pbtl .b.motion{background:var(--motion)}
.pbtl .b.on{outline:2px solid var(--ink);outline-offset:1px}
.pbtl .ph{position:absolute;top:0;bottom:0;width:2px;background:#e5484d;pointer-events:none;display:none}
.pbtlbar{display:flex;justify-content:space-between;align-items:center;gap:8px;margin:12px 0 6px}
.pbtlbar .z button{min-width:44px;min-height:44px;border-radius:12px;font-size:20px;border:1px solid var(--line);background:var(--surface);color:var(--ink)}
.pbkey{display:flex;flex-wrap:wrap;gap:6px}
.pbkey button{min-height:44px;padding:0 12px;border-radius:22px;border:1px solid var(--line);background:var(--surface);color:var(--ink);font-size:14px;display:inline-flex;align-items:center;gap:6px}
.pbkey button[aria-pressed="true"]{border-color:var(--ink);font-weight:600}
.pbkey i,.pbcard i{display:inline-block;width:10px;height:10px;border-radius:50%}
i.person{background:var(--person)}i.pet{background:var(--pet)}i.vehicle{background:var(--vehicle)}i.motion{background:var(--motion)}
.pbgrid{display:grid;grid-template-columns:repeat(auto-fill,minmax(160px,1fr));gap:10px;margin-top:10px}
.pbcard{all:unset;cursor:pointer;display:block;border-radius:12px;overflow:hidden;border:1px solid var(--line);background:var(--surface)}
.pbcard:focus-visible{outline:3px solid var(--accent,#3b82f6)}
.pbcard.on{border-color:var(--ink);box-shadow:0 0 0 2px var(--ink)}
.pbcard .th{position:relative;aspect-ratio:16/9;background:#111}
.pbcard .th img{width:100%;height:100%;object-fit:cover;display:block}
.pbcard .th em{position:absolute;right:6px;bottom:6px;background:rgba(0,0,0,.65);color:#fff;font-style:normal;font-size:12px;border-radius:6px;padding:1px 6px}
.pbcard .th b{position:absolute;left:6px;bottom:6px;background:rgba(0,0,0,.65);color:#fff;font-weight:400;font-size:12px;border-radius:6px;padding:1px 6px}
.pbcard .tx{padding:8px 10px;font-size:14px;display:flex;justify-content:space-between;gap:6px;align-items:center}
.pbcard .tx span{color:var(--ink-muted);font-size:13px}
</style>`;

const SVG = {
  prev: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 5h2v14H6zM20 5v14L9 12z"/></svg>',
  next: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M16 5h2v14h-2zM4 5v14l11-7z"/></svg>',
  back: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5V1L7 6l5 5V7a6 6 0 1 1-6 6H4a8 8 0 1 0 8-8z"/></svg>',
  fwd: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M12 5V1l5 5-5 5V7a6 6 0 1 0 6 6h2a8 8 0 1 1-8-8z"/></svg>',
  play: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M7 4v16l13-8z"/></svg>',
  pause: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 4h4v16H6zM14 4h4v16h-4z"/></svg>',
  dl: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M11 3h2v10l4-4 1.4 1.4L12 16.8 5.6 10.4 7 9l4 4zM4 19h16v2H4z"/></svg>',
  del: '<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M9 3h6l1 2h4v2H4V5h4zM6 9h12l-1 12H7z"/></svg>',
};

export async function recordingsPage(q, id, url) {
  if (DEMO) return `<div class="card flat"><h2>Recordings</h2><p class="sub">This is the demo, so there are no cameras and no recordings.
    On a real Genkan box this is where a camera's motion clips play back: a timeline of the day, thumbnails, and the cloud copy's state.</p></div>`;
  const all = await cameraList(q), cam = all.find(c => c.id === Number(id));
  if (!cam) return `<div class="card"><h2>Recordings</h2><p>That camera is not set up for the hub. <a href="/cameras">Back to the cameras</a>.</p></div>`;
  const pol = (await q(`SELECT record_motion, record_keep_days, record_cloud, record_cloud_days FROM hub_camera_ips WHERE ip = $1`, [cam.ip]).catch(() => []))[0] || {};
  const days = recordingDays(cam.id);
  const want = /^\d{8}$/.test(url.searchParams.get("day") || "") ? url.searchParams.get("day") : null;
  const pick = url.searchParams.get("clip") || "";
  const day = want || (/^\d{8}-\d{6}$/.test(pick) ? pick.slice(0, 8) : days[0]?.day) || null;
  const clips = day ? listRecordings(cam.id, 500, day).filter(r => r.ready).sort((a, b) => a.start - b.start) : [];
  const st = recorderStatus(cam.id);
  const keep = pol.record_motion
    ? `Recording on motion. Kept ${Number(pol.record_keep_days) || 14} days on this box${pol.record_cloud
        ? (cloudReady() ? `, ${Number(pol.record_cloud_days) || 30} days in the cloud (encrypted)` : "; the cloud copy is switched on but not set up yet") : ""}.`
    : "Recording is off for this camera; these clips are from before.";
  const head = (all.length > 1 ? `<style>.camsw{display:flex;gap:8px;overflow-x:auto;padding:2px 0 10px}.camsw a{flex:none;min-height:44px;display:inline-flex;align-items:center;padding:0 16px;border-radius:22px;border:1px solid var(--line);background:var(--surface);color:var(--ink);text-decoration:none}.camsw a[aria-current="page"]{background:var(--ink);color:var(--bg,#111)}</style>` + switcher(all, cam.id, "/recordings") : "")
    + `<div class="card flat"><h2 style="margin-bottom:2px">${esc(cam.name)}: recordings</h2>
    <p class="sub"><a href="/cameras/${cam.id}">&larr; Live view</a> &middot; ${esc(keep)} <a href="/cameras/settings">Change</a>${st.recording ? " &middot; <b>Recording now.</b>" : ""}</p></div>`;
  if (!days.length) return head + `<div class="card"><p>No clips yet. ${pol.record_motion ? "The next time the camera sees movement, the clip appears here."
    : `Switch on "Record when the camera sees movement" in <a href="/cameras/settings">Camera settings</a>.`}</p></div>`;
  const data = { cam: cam.id, day, pick, clips: clips.map(r => ({ id: r.id, s: r.start, e: r.end || r.start + 60000, k: KIND(r.what), w: r.what,
    thumb: r.thumb, cloud: r.cloud ? (r.sent >= r.pieces ? "sent" : "sending") : "" })) };
  const json = JSON.stringify(data).replace(/</g, "\\u003c");
  const kinds = [...new Set(data.clips.map(c => c.k))];
  const NAMES = { person: "People", pet: "Pets", vehicle: "Vehicles", motion: "Movement" };
  return head + CSS + `<div class="card pb">
  <div class="pbplayer"><video id="pbv" playsinline controls preload="metadata" aria-label="Recorded clip"></video>
    <div class="pbov" aria-live="polite"><span id="pbwhen"></span><span id="pbwhat"></span></div>
    ${clips.length ? "" : `<div class="pbempty">No clips on this day.</div>`}</div>
  <div class="pbctl" role="group" aria-label="Playback controls">
    <button type="button" onclick="pbStep(-1)" aria-label="Previous clip">${SVG.prev}</button>
    <button type="button" onclick="pbSkip(-10)" aria-label="Back 10 seconds">${SVG.back}<span>10</span></button>
    <button type="button" class="pbplay" id="pbpp" onclick="pbToggle()" aria-label="Play">${SVG.play}</button>
    <button type="button" onclick="pbSkip(10)" aria-label="Forward 10 seconds"><span>10</span>${SVG.fwd}</button>
    <button type="button" onclick="pbStep(1)" aria-label="Next clip">${SVG.next}</button>
    <button type="button" id="pbspeed" onclick="pbSpeed()" aria-label="Playback speed, 1 times">1&times;</button>
    <label><input type="checkbox" id="pball" checked> Play all</label>
    <a id="pbdl" href="#" aria-label="Download this clip">${SVG.dl}</a>
    <button type="button" class="pbdel" onclick="pbDelete()" aria-label="Delete this clip">${SVG.del}</button>
  </div>
  <h3 style="margin:14px 0 6px">Day</h3>
  <nav class="pbdays" aria-label="Days with recordings">${days.map(d => `<a href="/cameras/${cam.id}/recordings?day=${d.day}"${d.day === day ? ' aria-current="page"' : ""}>${esc(dayLabel(d.day))} <small>${d.n}</small></a>`).join("")}</nav>
  <div class="pbtlbar"><h3 style="margin:0">Timeline</h3><div class="z"><button type="button" onclick="pbZoom(-1)" aria-label="Zoom out">&minus;</button> <button type="button" onclick="pbZoom(1)" aria-label="Zoom in">+</button></div></div>
  <div class="pbtlwrap" id="pbtlw"><div class="pbtl" id="pbtl" role="slider" tabindex="0" aria-label="Time of day: tap to play from there" aria-valuemin="0" aria-valuemax="24" aria-valuenow="0"></div></div>
  <div class="pbkey" role="group" aria-label="Show">
    <button type="button" aria-pressed="true" data-k="" onclick="pbFilter(this)">All <small>${clips.length}</small></button>
    ${kinds.map(k => `<button type="button" aria-pressed="false" data-k="${k}" onclick="pbFilter(this)"><i class="${k}"></i>${NAMES[k]} <small>${data.clips.filter(c => c.k === k).length}</small></button>`).join("")}
  </div>
  <div class="pbgrid" id="pbgrid"></div>
</div>
<script>
var PB=${json};
(function(){
var v=document.getElementById('pbv'),tl=document.getElementById('pbtl'),tw=document.getElementById('pbtlw'),grid=document.getElementById('pbgrid');
var cur=-1,zoom=1,filt='',speeds=[1,2,4,8],si=0;
var d0=new Date(+PB.day.slice(0,4),+PB.day.slice(4,6)-1,+PB.day.slice(6,8)).getTime(),DAY=86400000;
var NAME={person:'Person',pet:'Pet',vehicle:'Vehicle',motion:'Movement'};
function hm(t){var d=new Date(t);return ('0'+d.getHours()).slice(-2)+':'+('0'+d.getMinutes()).slice(-2)+':'+('0'+d.getSeconds()).slice(-2);}
function dur(c){var s=Math.max(1,Math.round((c.e-c.s)/1000));return s>=60?Math.floor(s/60)+'m '+('0'+s%60).slice(-2)+'s':s+'s';}
function vis(){return PB.clips.map(function(c,i){return i;}).filter(function(i){return !filt||PB.clips[i].k===filt;});}
function drawTl(){tl.style.width=(zoom*100)+'%';var h='';for(var x=0;x<=24;x+=(zoom>=4?1:3))h+='<div class="h" style="left:'+(x/24*100)+'%">'+(x<24?('0'+x).slice(-2):'')+'</div>';
  vis().forEach(function(i){var c=PB.clips[i],l=(c.s-d0)/DAY*100,w=Math.max(.25,(c.e-c.s)/DAY*100);
    h+='<div class="b '+c.k+(i===cur?' on':'')+'" style="left:'+l+'%;width:'+w+'%"></div>';});
  tl.innerHTML=h+'<div class="ph" id="pbph"></div>';ph();}
function drawGrid(){grid.innerHTML=vis().slice().reverse().map(function(i){var c=PB.clips[i];
  return '<button type="button" class="pbcard'+(i===cur?' on':'')+'" data-i="'+i+'" onclick="pbPlay('+i+')" aria-label="'+NAME[c.k]+' at '+hm(c.s)+', '+dur(c)+'">'+
    '<div class="th">'+(c.thumb?'<img loading="lazy" alt="" src="/cameras/'+PB.cam+'/rec/'+c.id+'.jpg">':'')+'<b>'+hm(c.s).slice(0,5)+'</b><em>'+dur(c)+'</em></div>'+
    '<div class="tx"><span><i class="'+c.k+'"></i> '+NAME[c.k]+'</span><span>'+(c.cloud==='sent'?'In the cloud':c.cloud==='sending'?'Sending':'This box')+'</span></div></button>';}).join('')||'<p class="sub">Nothing of that kind on this day.</p>';}
function ph(){var p=document.getElementById('pbph');if(!p||cur<0)return;var c=PB.clips[cur],t=c.s+(v.currentTime||0)*1000;
  p.style.display='block';p.style.left=((t-d0)/DAY*100)+'%';tl.setAttribute('aria-valuenow',((t-d0)/3600000).toFixed(1));tl.setAttribute('aria-valuetext',hm(t));}
window.pbPlay=function(i,at,noScroll){if(i<0||i>=PB.clips.length)return;var c=PB.clips[i];cur=i;
  v.src='/cameras/'+PB.cam+'/rec/'+c.id+'.mp4';if(c.thumb)v.poster='/cameras/'+PB.cam+'/rec/'+c.id+'.jpg';
  v.playbackRate=speeds[si];v.onloadedmetadata=function(){if(at)v.currentTime=Math.min(at,Math.max(0,v.duration-0.5));v.playbackRate=speeds[si];};
  v.play().catch(function(){});document.getElementById('pbwhen').textContent=hm(c.s);document.getElementById('pbwhat').textContent=NAME[c.k];
  document.getElementById('pbdl').href='/cameras/'+PB.cam+'/rec/'+c.id+'.mp4?download';
  history.replaceState(null,'','?day='+PB.day+'&clip='+c.id);drawTl();drawGrid();
  var b=tl.querySelector('.b.on');if(b&&zoom>1)tw.scrollLeft=b.offsetLeft-tw.clientWidth/2;
  if(!noScroll)document.querySelector('.pbplayer').scrollIntoView({behavior:'smooth',block:'nearest'});};
window.pbToggle=function(){if(cur<0){var l=vis();if(l.length)pbPlay(l[l.length-1]);return;}if(v.paused)v.play();else v.pause();};
window.pbSkip=function(s){if(cur<0)return;var t=v.currentTime+s;if(t<0){var l=vis(),k=l.indexOf(cur);if(k>0)pbPlay(l[k-1],9999);else v.currentTime=0;}
  else if(v.duration&&t>v.duration){pbStep(1);}else v.currentTime=t;};
window.pbStep=function(d){var l=vis();if(!l.length)return;var k=l.indexOf(cur);k=k<0?l.length-1:k+d;if(k>=0&&k<l.length)pbPlay(l[k]);};
window.pbSpeed=function(){si=(si+1)%speeds.length;v.playbackRate=speeds[si];var b=document.getElementById('pbspeed');b.innerHTML=speeds[si]+'&times;';b.setAttribute('aria-label','Playback speed, '+speeds[si]+' times');};
window.pbZoom=function(d){zoom=Math.max(1,Math.min(24,d>0?zoom*2:zoom/2));drawTl();var p=document.getElementById('pbph');if(p&&zoom>1)tw.scrollLeft=p.offsetLeft-tw.clientWidth/2;};
window.pbFilter=function(b){filt=b.dataset.k;document.querySelectorAll('.pbkey button').forEach(function(x){x.setAttribute('aria-pressed',x===b?'true':'false');});drawTl();drawGrid();};
window.pbDelete=async function(){if(cur<0)return;var c=PB.clips[cur];if(!confirm('Delete the '+NAME[c.k].toLowerCase()+' clip from '+hm(c.s)+'? It is removed from this box and from the cloud.'))return;
  var r=await post('/api/camera',{id:PB.cam,action:'delete-clip',clip:c.id});if(typeof say==='function')say((r.j&&r.j.out)||'');
  if(r.r.ok&&r.j&&r.j.ok!==false){PB.clips.splice(cur,1);cur=-1;v.removeAttribute('src');v.load();var l=vis();if(l.length)pbPlay(l[l.length-1],0,true);else{drawTl();drawGrid();}}};
function seekTo(clientX){var r=tl.getBoundingClientRect(),t=d0+(clientX-r.left)/r.width*DAY,l=vis(),best=-1,bd=1e18;
  l.forEach(function(i){var c=PB.clips[i];var dd=t<c.s?c.s-t:t>c.e?t-c.e:0;if(dd<bd){bd=dd;best=i;}});
  if(best>=0){var c=PB.clips[best];pbPlay(best,t>c.s&&t<c.e?(t-c.s)/1000:0,true);}}
tl.addEventListener('click',function(e){seekTo(e.clientX);});
tl.addEventListener('keydown',function(e){if(e.key==='ArrowLeft'){pbStep(-1);e.preventDefault();}if(e.key==='ArrowRight'){pbStep(1);e.preventDefault();}});
v.addEventListener('timeupdate',ph);
v.addEventListener('play',function(){var b=document.getElementById('pbpp');b.innerHTML=${JSON.stringify(SVG.pause)};b.setAttribute('aria-label','Pause');});
v.addEventListener('pause',function(){var b=document.getElementById('pbpp');b.innerHTML=${JSON.stringify(SVG.play)};b.setAttribute('aria-label','Play');});
v.addEventListener('ended',function(){if(document.getElementById('pball').checked){var l=vis(),k=l.indexOf(cur);if(k>=0&&k+1<l.length)pbPlay(l[k+1],0,true);}});
document.addEventListener('keydown',function(e){if(/INPUT|TEXTAREA|SELECT/.test((e.target||{}).tagName||''))return;
  if(e.key===' '&&e.target===document.body){pbToggle();e.preventDefault();}});
drawTl();drawGrid();
var start=PB.clips.findIndex(function(c){return c.id===PB.pick;});
if(start<0)start=PB.clips.length-1;
if(start>=0){var c=PB.clips[start];cur=start;v.src='/cameras/'+PB.cam+'/rec/'+c.id+'.mp4';if(c.thumb)v.poster='/cameras/'+PB.cam+'/rec/'+c.id+'.jpg';
  document.getElementById('pbwhen').textContent=hm(c.s);document.getElementById('pbwhat').textContent=NAME[c.k];
  document.getElementById('pbdl').href='/cameras/'+PB.cam+'/rec/'+c.id+'.mp4?download';drawTl();drawGrid();
  if(PB.pick)v.play().catch(function(){});}
})();
</script>`;
}
