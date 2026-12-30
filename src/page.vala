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
         display:flex; flex-direction:column; align-items:center; min-height:100vh; box-sizing:border-box; }
  #modes { display:flex; gap:10px; padding:12px 10px 8px; width:100%; box-sizing:border-box; justify-content:center; }
  #modes button { flex:0 1 170px; background:#2b2b2b; color:#ccc; font-weight:600; }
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
  #bar { padding:14px 10px 6px; display:flex; gap:10px; justify-content:center; align-items:center; flex-wrap:wrap; }
  button { padding:10px 18px; font-size:16px; border-radius:10px; border:0; }
  #mute { background:#2f6feb; color:#fff; display:none; }
  #mute.muted { background:#e5a50a; color:#111; }
  #quit { background:#c01c28; color:#fff; }
  #msg { color:#aaa; font-size:14px; line-height:1.5; padding:0 16px 14px; max-width:92vw; }
</style>
</head>
<body>
<div id="modes">
  <button id="mCam">📷 摄像头</button>
  <button id="mMic">🎙️ 麦克风</button>
</div>
<div id="camPanel"><video id="v" autoplay muted playsinline></video></div>
<div id="micPanel">
  <div id="dot">🎙️</div>
  <div id="meter"><div id="meter-fill"></div></div>
</div>
<div id="bar">
  <button id="flip">切换前后摄像头</button>
  <button id="mute">静音</button>
  <button id="quit">停止并断开</button>
</div>
<div id="msg">正在初始化…</div>
<script>
const TOKEN = '__TOKEN__';
const video = document.getElementById('v');
const msg = document.getElementById('msg');
const mCamBtn = document.getElementById('mCam');
const mMicBtn = document.getElementById('mMic');
const flipBtn = document.getElementById('flip');
const muteBtn = document.getElementById('mute');
const camPanel = document.getElementById('camPanel');
const micPanel = document.getElementById('micPanel');
const dot = document.getElementById('dot');
const fill = document.getElementById('meter-fill');

const initParam = new URLSearchParams(location.search).get('mode');
let mode = (initParam === 'mic' || initParam === 'audio') ? 'mic' : 'cam';
let stream = null, pc = null, actx = null, analyser = null, raf = 0;
let cid = '', sessionGen = 0;
let facing = 'environment', closed = false, muted = false, switching = false;

function post(path, body, cidArg, extraQuery) {
  const c = (cidArg !== undefined) ? cidArg : cid;
  return fetch(path + '?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(c) + (extraQuery || ''), {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: body || ''
  });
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
  resetMeter();
}

function updateModeUI() {
  mCamBtn.classList.toggle('sel', mode === 'cam');
  mMicBtn.classList.toggle('sel', mode === 'mic');
  camPanel.style.display = mode === 'cam' ? 'block' : 'none';
  micPanel.style.display = mode === 'mic' ? 'block' : 'none';
  flipBtn.style.display = mode === 'cam' ? '' : 'none';
  muteBtn.style.display = mode === 'mic' ? '' : 'none';
  muteBtn.textContent = muted ? '取消静音' : '静音';
  muteBtn.classList.toggle('muted', muted);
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

async function switchMode(next) {
  if (closed || switching || (next === mode && pc !== null)) return;
  switching = true;
  mCamBtn.disabled = true; mMicBtn.disabled = true;
  const oldCid = cid;
  const gen = ++sessionGen;
  mode = next;
  muted = false;
  updateModeUI();
  cleanupMedia();
  if (oldCid) post('/stop', '', oldCid).catch(() => {});
  cid = Math.random().toString(36).slice(2) + Date.now().toString(36);
  const myCid = cid;
  const thisMode = mode;
  msg.textContent = thisMode === 'cam' ? '正在请求摄像头权限…' : '正在请求麦克风权限…';

  try {
    let track;
    if (thisMode === 'cam') {
      stream = await navigator.mediaDevices.getUserMedia({
        video: {facingMode: facing, width: {ideal: 1280}, height: {ideal: 720}, frameRate: {ideal: 30}},
        audio: false
      });
      track = stream.getVideoTracks()[0];
      video.srcObject = stream;
    } else {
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
    myPc.addTransceiver(track, {direction: 'sendonly', streams: [stream]});
    track.addEventListener('ended', () => {
      if (closed || pc !== myPc) return;
      post('/stop', '').catch(() => {});
      closeEverything(thisMode === 'cam' ? '摄像头已被系统停止' : '麦克风已被系统收回');
    });
    myPc.connectionstatechange = () => {
      if (closed || pc !== myPc) return;
      msg.textContent = '连接状态: ' + myPc.connectionState;
      if (myPc.connectionState === 'failed') {
        post('/stop', '').catch(() => {});
        closeEverything('连接失败');
      }
    };

    await myPc.createOffer().then(o => myPc.setLocalDescription(o));
    await waitIceComplete(myPc);
    if (closed || gen !== sessionGen || pc !== myPc) return;
    msg.textContent = '正在连接电脑…';
    const modeQuery = '&mode=' + (thisMode === 'cam' ? 'video' : 'audio');
    const r = await post('/offer', JSON.stringify({sdp: myPc.localDescription.sdp}), myCid, modeQuery);
    if (!r.ok) throw new Error(await r.text());
    const data = await r.json();
    if (closed || gen !== sessionGen || pc !== myPc) return;
    await myPc.setRemoteDescription({type: 'answer', sdp: data.sdp});
    msg.textContent = thisMode === 'cam'
      ? '已连接到电脑（可切后台短暂停留；点上方「麦克风」可直接切换）'
      : '已连接电脑虚拟麦克风 f45mic（点上方「摄像头」可直接切换）';
  } catch (err) {
    if (!closed && gen === sessionGen) {
      msg.textContent = '出错：' + err.message + '（可点上方按钮换另一种模式重试）';
    }
  } finally {
    switching = false;
    mCamBtn.disabled = false; mMicBtn.disabled = false;
  }
}

function closeEverything(text) {
  if (closed) return;
  closed = true;
  sessionGen++;
  cleanupMedia();
  msg.textContent = text || '已断开';
}

window.addEventListener('pagehide', () => {
  if (navigator.sendBeacon && cid) {
    navigator.sendBeacon('/stop?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(cid), '');
  }
});

mCamBtn.addEventListener('click', () => switchMode('cam'));
mMicBtn.addEventListener('click', () => switchMode('mic'));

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

muteBtn.addEventListener('click', () => {
  if (!stream || mode !== 'mic') return;
  muted = !muted;
  stream.getAudioTracks().forEach(t => t.enabled = !muted);
  updateModeUI();
  if (muted) resetMeter();
});

document.getElementById('quit').addEventListener('click', () => {
  post('/stop', '').finally(() => closeEverything('已停止，可关闭本页面或点上方重新选择模式'));
  // 允许用户之后再次选择模式重连
  setTimeout(() => { if (closed) { closed = false; msg.textContent = '已断开，点上方「摄像头」或「麦克风」可重新连接'; } }, 300);
});

setInterval(async () => {
  if (closed || !cid || !pc) return;
  try {
    const pr = await post('/ping', '');
    if (pr.status === 409) closeEverything('连接已被新的连接取代');
  } catch (e) {}
}, 2000);

switchMode(mode);
</script>
</body>
</html>
""".replace ("__TOKEN__", token);
    }
}
