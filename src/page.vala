namespace PhoneCamMic {

    public static string build_page (string token) {
        return """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Phone Cam &amp; Mic</title>
<style>
  body { margin:0; font-family:sans-serif; background:#111; color:#eee; text-align:center;
         display:flex; flex-direction:column; align-items:center; min-height:100vh; box-sizing:border-box;
         overscroll-behavior:none; }
  #modes { display:flex; gap:8px; padding:10px 10px 6px; width:100%; box-sizing:border-box; justify-content:center; }
  #modes button { flex:1 1 0; background:#2b2b2b; color:#ddd; font-size:26px; line-height:1.1;
                  padding:12px 0; min-width:0; }
  #modes button.sel { background:#3584e4; color:#fff; }
  button:disabled { opacity:0.55; }
  #camPanel { width:100%; }
  video { width:100%; max-height:68vh; background:#000; object-fit:contain; display:block; }
  #micPanel { display:none; padding:36px 0 44px; }
  #dot { width:110px; height:110px; margin:0 auto 18px; border-radius:50%; background:#2a2a2a;
         display:flex; align-items:center; justify-content:center; font-size:52px;
         border:4px solid #444; transition:border-color .15s, background .15s; }
  #meter { width:min(320px,80vw); height:12px; background:#2b2b2b; border-radius:6px; overflow:hidden; margin:0 auto; }
  #meter-fill { width:0%; height:100%; background:#3584e4; transition:width .08s; }
  #padPanel { display:none; width:100%; padding:6px 10px 0; box-sizing:border-box; }
  #earPanel { display:none; padding:30px 0 38px; text-align:center; }
  #earDot { font-size:64px; line-height:1.15; }
  #earHint { color:#aaa; font-size:15px; line-height:1.6; margin:14px 0 18px; }
  #earVol { width:74%; accent-color:#3584e4; }
  #padArea { position:relative; width:100%; height:58vh; background:#1b1b1b; border:1px solid #353535;
             border-radius:16px; touch-action:none; overscroll-behavior:contain; user-select:none;
             -webkit-user-select:none; display:flex; align-items:center; justify-content:center; }
  #padArea.active { border-color:#3584e4; background:#1a1f28; }
  #padArea.held { border-color:#e5a50a; }
  #padHint { color:#7a7a7a; font-size:14px; line-height:1.8; pointer-events:none; text-align:center; }
  #padFlash { height:20px; color:#888; font-size:13px; padding-top:6px; }
  #bar { padding:12px 10px 6px; display:flex; gap:8px; justify-content:center; align-items:center; flex-wrap:wrap; }
  button { padding:10px 16px; font-size:16px; border-radius:10px; border:0; }
  .chk { display:flex; align-items:center; justify-content:center; gap:10px; margin-top:18px;
         font-size:17px; color:#ccc; }
  .chk input { width:24px; height:24px; accent-color:#3584e4; }
  .padBtn { background:#2b2b2b; color:#ddd; display:none; }
  .padBtn.on { background:#e5a50a; color:#111; }
  #quit { background:#c01c28; color:#fff; }
  #msg { color:#aaa; font-size:14px; line-height:1.5; padding:0 16px 14px; max-width:92vw; }
</style>
</head>
<body>
<div id="modes">
  <button id="mCam" title="摄像头" aria-label="摄像头">📷</button>
  <button id="mMic" title="麦克风" aria-label="麦克风">🎙️</button>
  <button id="mPad" title="触摸板" aria-label="触摸板">🖱️</button>
  <button id="mEar" title="耳机" aria-label="耳机">🎧</button>
</div>
<div id="camPanel"><video id="v" autoplay muted playsinline></video></div>
<div id="micPanel">
  <div id="dot">🎙️</div>
  <div id="meter"><div id="meter-fill"></div></div>
  <label class="chk"><input type="checkbox" id="micMute">静音</label>
</div>
<div id="padPanel">
  <div id="padArea"><div id="padHint">正在连接…</div></div>
  <div id="padFlash"></div>
</div>
<div id="earPanel">
  <div id="earDot">🎧</div>
  <div id="earHint">正在连接电脑…</div>
  <input id="earVol" type="range" min="0" max="100" value="100" aria-label="音量">
</div>
<audio id="earAudio" autoplay playsinline></audio>
<div id="bar">
  <button id="flip">切换前后摄像头</button>
  <button id="pLeft" class="padBtn">左键</button>
  <button id="pRight" class="padBtn">右键</button>
  <button id="pMid" class="padBtn">中键</button>
  <button id="pDrag" class="padBtn">拖动</button>
  <button id="quit">停止并断开</button>
</div>
<div id="msg"></div>
<script>
const TOKEN = '__TOKEN__';
const video = document.getElementById('v');
const msg = document.getElementById('msg');
const mCamBtn = document.getElementById('mCam');
const mMicBtn = document.getElementById('mMic');
const mPadBtn = document.getElementById('mPad');
const mEarBtn = document.getElementById('mEar');
const earPanel = document.getElementById('earPanel');
const earHint = document.getElementById('earHint');
const earVol = document.getElementById('earVol');
const earAudio = document.getElementById('earAudio');
const flipBtn = document.getElementById('flip');
const micMute = document.getElementById('micMute');
const camPanel = document.getElementById('camPanel');
const micPanel = document.getElementById('micPanel');
const padPanel = document.getElementById('padPanel');
const padArea = document.getElementById('padArea');
const padHint = document.getElementById('padHint');
const padFlash = document.getElementById('padFlash');
const dragBtn = document.getElementById('pDrag');
const dot = document.getElementById('dot');
const fill = document.getElementById('meter-fill');
const padBtns = document.querySelectorAll('.padBtn');

const initParam = new URLSearchParams(location.search).get('mode');
let mode = (initParam === 'mic' || initParam === 'audio') ? 'mic'
         : (initParam === 'pad') ? 'pad'
         : (initParam === 'ear') ? 'ear' : 'cam';
let stream = null, pc = null, actx = null, analyser = null, raf = 0;
let cid = '', sessionGen = 0;
let facing = 'environment', closed = false, muted = false, switching = false;

let padWs = null, padReady = false, dragHeld = false;
let touch = {count: 0, startX: 0, startY: 0, lastX: 0, lastY: 0, startT: 0, moved: 0, hold: 0, dragging: false, acc: 0};
let pendX = 0, pendY = 0, pendRaf = 0;

function post(path, body, cidArg, extraQuery) {
  const c = (cidArg !== undefined) ? cidArg : cid;
  return fetch(path + '?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(c) + (extraQuery || ''), {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: body || ''
  });
}

function newCid() {
  return Math.random().toString(36).slice(2) + Date.now().toString(36);
}

function resetMeter() {
  cancelAnimationFrame(raf);
  fill.style.width = '0%';
  dot.style.borderColor = '#444';
  dot.style.background = '#2a2a2a';
}

function startMeter() {
  try {
    actx = new (window.AudioContext || window.webkitAudioContext)();
    const src = actx.createMediaStreamSource(stream);
    analyser = actx.createAnalyser();
    analyser.fftSize = 1024;
    src.connect(analyser);
    const data = new Float32Array(analyser.fftSize);
    function tick() {
      if (closed || !analyser) return;
      analyser.getFloatTimeDomainData(data);
      let sum = 0;
      for (let i = 0; i < data.length; i++) sum += data[i] * data[i];
      const rms = muted ? 0 : Math.sqrt(sum / data.length);
      const pct = Math.min(100, Math.round(rms * 400));
      fill.style.width = pct + '%';
      dot.style.borderColor = rms > 0.02 ? '#2ec27e' : '#444';
      dot.style.background = rms > 0.02 ? '#173d2a' : '#2a2a2a';
      raf = requestAnimationFrame(tick);
    }
    tick();
  } catch (e) {}
}

function cleanupMedia() {
  cancelAnimationFrame(raf);
  analyser = null;
  if (stream) { stream.getTracks().forEach(t => t.stop()); stream = null; }
  if (pc) { pc.close(); pc = null; }
  if (actx) { actx.close().catch(() => {}); actx = null; }
  video.srcObject = null;
  try { earAudio.pause(); earAudio.srcObject = null; } catch (e) {}
  resetMeter();
}

// 安卓上摄像头偶尔报 “Starting videoinput failed”（设备正被别的应用/上一次会话占用），
// 自动退避重试几次，比让用户手动再点一遍靠谱。
async function openCamera() {
  // 安卓浏览器（尤其 Firefox）在相机刚被上个会话占用时会给 NotReadableError，
  // 而且释放得慢：先用三档参数各试一次，整轮失败再等 2 秒重来，共 3 轮。
  const ladder = [
    {video: {facingMode: facing, width: {ideal: 1280}, height: {ideal: 720}, frameRate: {ideal: 30}}, audio: false},
    {video: {facingMode: facing}, audio: false},
    {video: true, audio: false}
  ];
  const sleep = (ms) => new Promise(r => setTimeout(r, ms));
  let last = null;
  for (let round = 0; round < 3; round++) {
    for (let i = 0; i < ladder.length; i++) {
      try {
        return await navigator.mediaDevices.getUserMedia(ladder[i]);
      } catch (e) {
        last = e;
        const why = (e && (e.name || e.message)) ? (e.name || e.message) : '未知';
        msg.textContent = '摄像头启动失败（' + why + '）：第 ' + (round + 1) + '/3 轮，第 ' + (i + 1) + '/3 档参数…';
        await sleep(800);
      }
    }
    if (round < 2) {
      msg.textContent = '摄像头被占用，2 秒后重试（' + (round + 1) + '/3 轮已试）…';
      await sleep(2000);
    }
  }
  throw last || new Error('摄像头启动失败');
}

function updateModeUI() {
  mCamBtn.classList.toggle('sel', mode === 'cam');
  mMicBtn.classList.toggle('sel', mode === 'mic');
  mPadBtn.classList.toggle('sel', mode === 'pad');
  mEarBtn.classList.toggle('sel', mode === 'ear');
  camPanel.style.display = mode === 'cam' ? 'block' : 'none';
  micPanel.style.display = mode === 'mic' ? 'block' : 'none';
  padPanel.style.display = mode === 'pad' ? 'block' : 'none';
  earPanel.style.display = mode === 'ear' ? 'block' : 'none';
  flipBtn.style.display = mode === 'cam' ? '' : 'none';
  micMute.checked = muted;
  padBtns.forEach(b => { b.style.display = mode === 'pad' ? '' : 'none'; });
}

function waitIceComplete(peer) {
  if (peer.iceGatheringState === 'complete') return Promise.resolve();
  return new Promise(resolve => {
    const timer = setTimeout(done, 4000);
    function done() { clearTimeout(timer); peer.removeEventListener('icegatheringstatechange', check); resolve(); }
    function check() { if (peer.iceGatheringState === 'complete') done(); }
    peer.addEventListener('icegatheringstatechange', check);
  });
}

// ---------------- 触摸板 ----------------

function padSend(line) {
  if (padWs && padWs.readyState === 1) {
    try { padWs.send(line); } catch (e) {}
  }
}

function queueMove(dx, dy) {
  pendX += dx;
  pendY += dy;
  if (pendRaf) return;
  pendRaf = requestAnimationFrame(() => {
    pendRaf = 0;
    if (Math.abs(pendX) < 0.05 && Math.abs(pendY) < 0.05) { pendX = 0; pendY = 0; return; }
    padSend('m,' + pendX.toFixed(2) + ',' + pendY.toFixed(2));
    pendX = 0; pendY = 0;
  });
}

function flash(text) {
  padFlash.textContent = text || '';
}

function closePad() {
  if (touch.hold) { clearTimeout(touch.hold); touch.hold = 0; }
  touch.count = 0;
  touch.dragging = false;
  if (dragHeld) { padSend('b,272,0'); dragHeld = false; dragBtn.classList.remove('on'); dragBtn.textContent = '拖动'; }
  pendX = 0; pendY = 0;
  if (pendRaf) { cancelAnimationFrame(pendRaf); pendRaf = 0; }
  const w = padWs;
  padWs = null;
  padReady = false;
  padArea.classList.remove('active');
  padArea.classList.remove('held');
  if (w) { try { w.close(); } catch (e) {} }
}

function openPad() {
  if (closed) return;
  if (mode === 'pad' && padWs) return;
  // 让进行中的摄像头/麦克风连接流程作废，避免它稍后把媒体流接回来
  sessionGen++;
  const oldCid = cid;
  const hadPc = pc !== null;
  closePad();
  cleanupMedia();
  if (oldCid && hadPc) post('/stop', '', oldCid, '&sw=1').catch(() => {});
  mode = 'pad';
  updateModeUI();
  cid = newCid();
  const myCid = cid;
  padHint.innerHTML = '正在连接电脑…';
  flash('');

  const proto = location.protocol === 'https:' ? 'wss://' : 'ws://';
  let ws;
  try {
    ws = new WebSocket(proto + location.host + '/pad?t=' + encodeURIComponent(TOKEN) +
                       '&cid=' + encodeURIComponent(myCid));
  } catch (e) {
    msg.textContent = '触摸板通道建立失败：' + e.message;
    return;
  }
  padWs = ws;
  ws.onopen = () => {};
  ws.onmessage = (ev) => {
    if (padWs !== ws) return;
    if (ev.data === 'ok') {
      padReady = true;
      padHint.innerHTML = '单指滑动 = 移动光标 · 轻点 = 左键<br>' +
                          '按住 0.3 秒再滑动 = 拖拽<br>' +
                          '双指滑动 = 滚动 · 双指轻点 = 右键<br>三指轻点 = 中键';
    } else if (typeof ev.data === 'string' && ev.data.indexOf('err') === 0) {
      padReady = false;
      padHint.innerHTML = '电脑端无法创建虚拟触摸板';
      msg.textContent = '电脑端拒绝了触摸板会话（/dev/uinput 不可写，需要 root 加 udev 规则）';
    }
  };
  ws.onclose = () => {
    if (padWs !== ws) return;
    padWs = null;
    padReady = false;
    padArea.classList.remove('active');
    if (!closed && mode === 'pad') {
      padHint.innerHTML = '';
    }
  };
  ws.onerror = () => {
    if (padWs === ws) padReady = false;
    if (!closed && mode === 'pad') {
      msg.textContent = '触摸板通道出错：请重新扫码打开页面并接受证书后再试';
    }
  };
}

padArea.addEventListener('touchstart', (e) => {
  e.preventDefault();
  if (!padReady) return;
  if (touch.hold) { clearTimeout(touch.hold); touch.hold = 0; }
  padArea.classList.add('active');
  if (e.touches.length === 1) {
    touch.count = 1;
    touch.startX = touch.lastX = e.touches[0].clientX;
    touch.startY = touch.lastY = e.touches[0].clientY;
    touch.startT = Date.now();
    touch.moved = 0;
    touch.dragging = false;
    touch.hold = setTimeout(() => {
      touch.hold = 0;
      if (touch.count === 1 && touch.moved < 8 && !touch.dragging) {
        touch.dragging = true;
        padSend('b,272,1');
        padArea.classList.add('held');
        flash('拖拽中（抬起手指结束）');
      }
    }, 300);
  } else if (e.touches.length === 2) {
    touch.count = 2;
    touch.startT = Date.now();
    touch.moved = 0;
    touch.acc = 0;
    touch.lastX = (e.touches[0].clientX + e.touches[1].clientX) / 2;
    touch.lastY = (e.touches[0].clientY + e.touches[1].clientY) / 2;
  } else if (e.touches.length >= 3) {
    touch.count = 3;
    touch.startT = Date.now();
    touch.moved = 0;
    touch.lastX = 0;
    touch.lastY = 0;
  }
}, {passive: false});

padArea.addEventListener('touchmove', (e) => {
  e.preventDefault();
  if (!padReady) return;
  if (touch.count === 1 && e.touches.length === 1) {
    const t = e.touches[0];
    const dx = t.clientX - touch.lastX;
    const dy = t.clientY - touch.lastY;
    touch.lastX = t.clientX;
    touch.lastY = t.clientY;
    touch.moved += Math.abs(dx) + Math.abs(dy);
    if (touch.hold && touch.moved > 8) { clearTimeout(touch.hold); touch.hold = 0; }
    queueMove(dx * 1.7, dy * 1.7);
  } else if (touch.count === 2 && e.touches.length === 2) {
    const mx = (e.touches[0].clientX + e.touches[1].clientX) / 2;
    const my = (e.touches[0].clientY + e.touches[1].clientY) / 2;
    const dx = mx - touch.lastX;
    const dy = my - touch.lastY;
    touch.lastX = mx;
    touch.lastY = my;
    touch.moved += Math.abs(dx) + Math.abs(dy);
    touch.acc += dy;
    if (Math.abs(touch.acc) >= 18) {
      const steps = -touch.acc / 18;
      touch.acc = 0;
      padSend('s,' + steps.toFixed(2) + ',0');
      flash('滚动');
    }
  }
}, {passive: false});

padArea.addEventListener('touchend', (e) => {
  e.preventDefault();
  if (touch.hold) { clearTimeout(touch.hold); touch.hold = 0; }
  const dt = Date.now() - touch.startT;
  const quick = dt < 280 && touch.moved < 14;
  if (touch.count === 1) {
    if (touch.dragging) {
      touch.dragging = false;
      padSend('b,272,0');
      padArea.classList.remove('held');
      flash('拖拽结束');
    } else if (quick) {
      padSend('c,272');
      flash('左键单击');
    }
  } else if (touch.count === 2) {
    if (quick) { padSend('c,273'); flash('右键单击'); }
  } else if (touch.count === 3) {
    if (quick) { padSend('c,274'); flash('中键单击'); }
  }
  if (e.touches.length === 0) {
    touch.count = 0;
    padArea.classList.remove('active');
    padArea.classList.remove('held');
  } else {
    touch.count = 0;
  }
}, {passive: false});

padArea.addEventListener('touchcancel', (e) => {
  e.preventDefault();
  if (touch.hold) { clearTimeout(touch.hold); touch.hold = 0; }
  if (touch.dragging) { padSend('b,272,0'); touch.dragging = false; }
  touch.count = 0;
  padArea.classList.remove('active');
  padArea.classList.remove('held');
}, {passive: false});

// ---------------- 摄像头 / 麦克风 ----------------

async function switchMode(next) {
  if (closed || switching || (next === mode && pc !== null)) return;
  switching = true;
  mCamBtn.disabled = true; mMicBtn.disabled = true; mPadBtn.disabled = true; mEarBtn.disabled = true;
  const oldCid = cid;
  const gen = ++sessionGen;
  closePad();
  mode = next;
  muted = false;
  updateModeUI();
  cleanupMedia();
  if (oldCid) post('/stop', '', oldCid, '&sw=1').catch(() => {});
  cid = newCid();
  const myCid = cid;
  const thisMode = mode;

  try {
    let track = null;
    if (thisMode === 'cam') {
      stream = await openCamera();
      track = stream.getVideoTracks()[0];
      video.srcObject = stream;
    } else if (thisMode === 'mic') {
      stream = await navigator.mediaDevices.getUserMedia({
        video: false,
        audio: {echoCancellation: true, noiseSuppression: true, autoGainControl: true, channelCount: {ideal: 1}}
      });
      track = stream.getAudioTracks()[0];
      startMeter();
    }
    if (closed || gen !== sessionGen) { cleanupMedia(); return; }

    const myPc = new RTCPeerConnection({iceServers: []});
    pc = myPc;
    if (thisMode === 'ear') {
      myPc.addTransceiver('audio', {direction: 'recvonly'});
      myPc.ontrack = (ev) => {
        if (closed || pc !== myPc) return;
        earAudio.srcObject = (ev.streams && ev.streams[0]) ? ev.streams[0] : new MediaStream([ev.track]);
        earAudio.volume = earVol.value / 100;
        earAudio.play().catch(() => {});
        earHint.textContent = '已连接';
      };
    } else {
      myPc.addTransceiver(track, {direction: 'sendonly', streams: [stream]});
      track.addEventListener('ended', () => {
        if (closed || pc !== myPc) return;
        post('/stop', '').catch(() => {});
        closeEverything(thisMode === 'cam' ? '摄像头已被系统停止' : '麦克风已被系统收回');
      });
    }
    myPc.onconnectionstatechange = () => {
      if (closed || pc !== myPc) return;
      if (myPc.connectionState === 'failed') {
        post('/stop', '').catch(() => {});
        closeEverything('连接失败');
      }
    };

    await myPc.createOffer().then(o => myPc.setLocalDescription(o));
    await waitIceComplete(myPc);
    if (closed || gen !== sessionGen || pc !== myPc) return;
    const modeQuery = '&mode=' + (thisMode === 'cam' ? 'video' : (thisMode === 'mic' ? 'audio' : 'ear'));
    const r = await post('/offer', JSON.stringify({sdp: myPc.localDescription.sdp}), myCid, modeQuery);
    if (!r.ok) throw new Error(await r.text());
    const data = await r.json();
    if (closed || gen !== sessionGen || pc !== myPc) return;
    await myPc.setRemoteDescription({type: 'answer', sdp: data.sdp});
  } catch (err) {
    if (!closed && gen === sessionGen) {
      let t = (err && err.message) ? err.message : String(err);
      if (/videoinput|NotReadable|TrackStart|could not start/i.test(t) || (err && err.name === 'NotReadableError')) {
        t = '摄像头启动失败[' + ((err && err.name) ? err.name : t) + ']：先把手机上其它用相机的应用（相机、微信、视频通话）关掉，或把本页面彻底关掉（不要在后台留着）重新扫码';
      }
      msg.textContent = '出错：' + t;
    }
  } finally {
    switching = false;
    mCamBtn.disabled = false; mMicBtn.disabled = false; mPadBtn.disabled = false; mEarBtn.disabled = false;
  }
}

function closeEverything(text) {
  if (closed) return;
  closed = true;
  sessionGen++;
  closePad();
  cleanupMedia();
  msg.textContent = text || '';
}

window.addEventListener('pagehide', () => {
  closePad();
  if (navigator.sendBeacon && cid && pc) {
    navigator.sendBeacon('/stop?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(cid), '');
  }
});

mCamBtn.addEventListener('click', () => switchMode('cam'));
mMicBtn.addEventListener('click', () => switchMode('mic'));
mPadBtn.addEventListener('click', () => openPad());
mEarBtn.addEventListener('click', () => switchMode('ear'));

earVol.addEventListener('input', () => {
  earAudio.volume = earVol.value / 100;
});

document.getElementById('pLeft').addEventListener('click', () => padSend('c,272'));
document.getElementById('pRight').addEventListener('click', () => padSend('c,273'));
document.getElementById('pMid').addEventListener('click', () => padSend('c,274'));
dragBtn.addEventListener('click', () => {
  dragHeld = !dragHeld;
  padSend('b,272,' + (dragHeld ? '1' : '0'));
  dragBtn.classList.toggle('on', dragHeld);
  dragBtn.textContent = dragHeld ? '松开拖动' : '拖动';
});

flipBtn.addEventListener('click', async () => {
  if (!stream || !pc || mode !== 'cam') return;
  const nextFacing = facing === 'environment' ? 'user' : 'environment';
  try {
    const ns = await navigator.mediaDevices.getUserMedia({video: {facingMode: nextFacing}, audio: false});
    const track = ns.getVideoTracks()[0];
    await pc.getSenders()[0].replaceTrack(track);
    stream.getTracks().forEach(t => t.stop());
    stream = ns;
    facing = nextFacing;
    video.srcObject = ns;
  } catch (e) { msg.textContent = '切换失败: ' + e.message; }
});

function applyMicMute() {
  if (!stream) return;
  const tracks = stream.getAudioTracks();
  tracks.forEach(t => { t.enabled = !muted; });
  if (pc && pc.getSenders) {
    const snd = pc.getSenders().find(x => x.track === tracks[0]) || pc.getSenders()[0];
    if (snd && snd.replaceTrack) {
      // 双保险：Firefox 对 enabled=false 的 sender 有时不立刻停/恢复发送
      snd.replaceTrack(muted ? null : (tracks[0] || null)).catch(() => {});
    }
  }
}

micMute.addEventListener('change', () => {
  if (!stream || mode !== 'mic') { micMute.checked = muted; return; }
  muted = micMute.checked;
  applyMicMute();
  updateModeUI();
  if (!raf && !muted) startMeter();   // 兜底：万一循环被停过就重新起
});

document.getElementById('quit').addEventListener('click', () => {
  closePad();
  post('/stop', '').finally(() => closeEverything(''));
  // 允许用户之后再次选择模式重连
  setTimeout(() => {
    if (closed) {
      closed = false;
      msg.textContent = '';
    }
  }, 300);
});

setInterval(async () => {
  if (closed || !cid) return;
  if (mode === 'pad') {
    if (padWs && padWs.readyState === 1) { try { padWs.send('p'); } catch (e) {} }
    return;
  }
  if (!pc) return;
  try {
    const pr = await post('/ping', '');
    if (pr.status === 409) closeEverything('连接已被新的连接取代');
  } catch (e) {}
}, 2000);

if (mode === 'pad') {
  openPad();
} else {
  switchMode(mode);
}
</script>
</body>
</html>
""".replace ("__TOKEN__", token);
    }
}
