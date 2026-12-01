// gist: offers the meeting page a camera that shows the gist logo. Only video is replaced; a request for the
// microphone is passed to the browser exactly as before.
(() => {
  const media = navigator.mediaDevices;
  if (!media || media.__gistCamera) return;
  media.__gistCamera = true;
  const request = media.getUserMedia.bind(media);
  const list = media.enumerateDevices.bind(media);
  const picture = new Image();
  picture.src = '__PICTURE__';
  let track = null;

  function cameraTrack() {
    const canvas = document.createElement('canvas');
    canvas.width = 640;
    canvas.height = 360;
    const context = canvas.getContext('2d');
    const paint = () => {
      context.fillStyle = '#1E1E1E';
      context.fillRect(0, 0, 640, 360);
      if (picture.complete && picture.naturalWidth) context.drawImage(picture, 0, 0, 640, 360);
    };
    paint();
    const stream = canvas.captureStream(5);
    const video = stream.getVideoTracks()[0];
    // a canvas only sends a frame when it is drawn on, so keep drawing while the track lives
    const timer = setInterval(() => { if (video.readyState === 'ended') clearInterval(timer); else paint(); }, 200);
    return video;
  }

  media.getUserMedia = async (constraints) => {
    if (!constraints || !constraints.video) return request(constraints);
    const audio = constraints.audio ? (await request({ audio: constraints.audio })).getAudioTracks() : [];
    if (!track || track.readyState === 'ended') track = cameraTrack();
    return new MediaStream([...audio, track.clone()]);
  };

  media.enumerateDevices = async () => {
    const devices = await list();
    if (devices.some((d) => d.kind === 'videoinput')) return devices;
    const camera = { deviceId: 'gist-camera', groupId: 'gist', kind: 'videoinput', label: 'gist camera' };
    camera.toJSON = () => ({ deviceId: camera.deviceId, groupId: camera.groupId, kind: camera.kind, label: camera.label });
    return [...devices, camera];
  };
})();
