// YouTube rarely calls navigator.mediaSession.setPositionState, so Zen has no length or position to hand to
// macOS until you pause. Report them on every play, pause, seek, rate or video change. Nothing else is touched.
(() => {
  // Content scripts see an Xray view of the page; the page's own mediaSession is what Zen publishes.
  const page = window.wrappedJSObject || window;
  let video = null;

  function report() {
    const v = video;
    const session = page.navigator && page.navigator.mediaSession;
    if (!v || !session || typeof session.setPositionState !== "function") return;
    const duration = v.duration;
    if (!Number.isFinite(duration) || duration <= 0) return;   // live streams and ads mid-load have none
    const state = {
      duration,
      position: Math.min(Math.max(v.currentTime || 0, 0), duration),
      playbackRate: v.paused ? 1 : (v.playbackRate > 0 ? v.playbackRate : 1)
    };
    try {
      session.setPositionState(typeof cloneInto === "function" ? cloneInto(state, page) : state);
    } catch (_) { /* a page mid-navigation can reject it; the next event reports again */ }
  }

  const events = ["play", "playing", "pause", "seeked", "ratechange", "loadedmetadata", "durationchange"];
  function attach() {
    const next = document.querySelector("#movie_player video, video.html5-main-video, video");
    if (next === video) return;
    if (video) events.forEach(e => video.removeEventListener(e, report));
    video = next;
    if (video) { events.forEach(e => video.addEventListener(e, report)); report(); }
  }

  // YouTube is a single-page app: the player element can be swapped on navigation.
  window.addEventListener("yt-navigate-finish", attach);
  document.addEventListener("yt-page-data-updated", attach);
  attach();
  // Cheap safety net for players created after load (a check, not a timer on the video).
  new MutationObserver(() => { if (!video || !video.isConnected) attach(); })
    .observe(document.documentElement, { childList: true, subtree: true });
})();
