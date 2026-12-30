namespace PhoneCam {

    public static string build_page (string token) {
        return """<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<title>Phone Cam</title>
<style>
  body { margin:0; font-family:sans-serif; background:#111; color:#eee; text-align:center; }
  video { width:100%; max-height:78vh; background:#000; object-fit:contain; }
  #bar { padding:10px; display:flex; gap:10px; justify-content:center; align-items:center; flex-wrap:wrap; }
  button { padding:8px 16px; font-size:16px; border-radius:8px; border:0; }
  #msg { color:#aaa; font-size:14px; padding-bottom:8px; }
</style>
</head>
<body>
<video id="v" autoplay muted playsinline></video>
<div id="bar">
  <button id="flip">切换前后摄像头</button>
  <button id="quit">停止并断开</button>
</div>
<div id="msg">正在请求摄像头权限…</div>
<script>
const TOKEN = '__TOKEN__';
const CID = Math.random().toString(36).slice(2) + Date.now().toString(36);
const video = document.getElementById('v');
const msg = document.getElementById('msg');
let stream = null;
let pc = null;
let facing = 'environment';
let closed = false;

function post(path, body) {
  return fetch(path + '?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(CID), {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: body || ''
  });
}

function closeEverything(text) {
  if (closed) return;
  closed = true;
  if (stream) stream.getTracks().forEach(t => t.stop());
  if (pc) pc.close();
  video.srcObject = null;
  msg.textContent = text || '已断开';
}

navigator.sendBeacon && window.addEventListener('pagehide', () => {
  navigator.sendBeacon('/stop?t=' + encodeURIComponent(TOKEN) + '&cid=' + encodeURIComponent(CID), '');
});

async function openCamera() {
  stream = await navigator.mediaDevices.getUserMedia({
    video: {facingMode: facing, width: {ideal: 1280}, height: {ideal: 720}, frameRate: {ideal: 30}},
    audio: false
  });
  video.srcObject = stream;
  stream.getVideoTracks()[0].addEventListener('ended', () => {
    post('/stop', '').catch(() => {});
    closeEverything('摄像头权限已被停止');
  });
}

function waitIceComplete(pc) {
  if (pc.iceGatheringState === 'complete') return Promise.resolve();
  return new Promise(resolve => {
    const timer = setTimeout(done, 4000);
    function done() { clearTimeout(timer); pc.removeEventListener('icegatheringstatechange', check); resolve(); }
    function check() { if (pc.iceGatheringState === 'complete') done(); }
    pc.addEventListener('icegatheringstatechange', check);
  });
}

async function start() {
  try {
    await openCamera();
    pc = new RTCPeerConnection({iceServers: []});
    pc.addTransceiver(stream.getVideoTracks()[0], {direction: 'sendonly', streams: [stream]});
    pc.connectionstatechange = () => {
      msg.textContent = '连接状态: ' + pc.connectionState;
      if (pc.connectionState === 'failed') {
        post('/stop', '').catch(() => {});
        closeEverything('连接失败');
      }
    };
    await pc.createOffer().then(o => pc.setLocalDescription(o));
    await waitIceComplete(pc);
    msg.textContent = '正在连接电脑…';
    const r = await post('/offer', JSON.stringify({sdp: pc.localDescription.sdp}));
    if (!r.ok) throw new Error(await r.text());
    const data = await r.json();
    await pc.setRemoteDescription({type: 'answer', sdp: data.sdp});
    msg.textContent = '已连接到电脑（可切后台短暂停留，关闭页面即断开）';
    setInterval(async () => {
      if (closed) return;
      try {
        const pr = await post('/ping', '');
        if (pr.status === 409) closeEverything('连接已被新的连接取代');
      } catch (e) {}
    }, 2000);
  } catch (err) {
    msg.textContent = '出错：' + err.message;
  }
}

document.getElementById('flip').addEventListener('click', async () => {
  if (!stream || !pc) return;
  facing = facing === 'environment' ? 'user' : 'environment';
  try {
    const ns = await navigator.mediaDevices.getUserMedia({video: {facingMode: facing}, audio: false});
    const track = ns.getVideoTracks()[0];
    await pc.getSenders()[0].replaceTrack(track);
    stream.getTracks().forEach(t => t.stop());
    stream = ns;
    video.srcObject = ns;
  } catch (e) { msg.textContent = '切换失败: ' + e.message; }
});

document.getElementById('quit').addEventListener('click', () => {
  post('/stop', '').finally(() => closeEverything('已停止，可关闭本页面'));
});

start();
</script>
</body>
</html>
""".replace ("__TOKEN__", token);
    }
}
