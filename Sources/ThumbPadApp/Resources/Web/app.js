(() => {
  "use strict";

  const STORAGE_KEYS = {
    creds: "thumbpad.credentials.v1",
    hand: "thumbpad.hand.v1",
    sens: "thumbpad.sensitivity.v1",
    scrollSpeed: "thumbpad.scrollSpeed.v1",
    audioTick: "thumbpad.audioTick.v1",
    edgeScroll: "thumbpad.edgeScroll.v1",
    hideTopBar: "thumbpad.hideTopBar.v1"
  };

  // DOM elements
  const body = document.body;
  const padEl = document.getElementById("pad");
  const topBarEl = document.getElementById("topBar");
  const revealTopBarRowEl = document.getElementById("revealTopBarRow");
  const revealTopBarBtn = document.getElementById("revealTopBarBtn");
  const hideTopBarToggle = document.getElementById("hideTopBarToggle");
  const padHintEl = document.getElementById("padHint");
  const edgeScrollZoneEl = document.getElementById("edgeScrollZone");
  const edgeScrollTextEl = document.getElementById("edgeScrollText");
  const edgeScrollGlowEl = document.getElementById("edgeScrollGlow");
  const edgeFullBtn = document.getElementById("edgeFullBtn");
  const edgeStealthBtn = document.getElementById("edgeStealthBtn");
  const edgeOffBtn = document.getElementById("edgeOffBtn");
  const rippleLayerEl = document.getElementById("rippleLayer");
  const statusBtn = document.getElementById("statusBtn");
  const statusTextEl = document.getElementById("statusText");
  const dragReleasePill = document.getElementById("dragReleasePill");
  const settingsBtn = document.getElementById("settingsBtn");

  // Settings elements
  const settingsModal = document.getElementById("settingsModal");
  const settingsBackdrop = document.getElementById("settingsBackdrop");
  const closeSettingsBtn = document.getElementById("closeSettingsBtn");
  const handLeftBtn = document.getElementById("handLeftBtn");
  const handRightBtn = document.getElementById("handRightBtn");
  const sensSlider = document.getElementById("sensSlider");
  const sensValue = document.getElementById("sensValue");
  const scrollSpeedSlider = document.getElementById("scrollSpeedSlider");
  const scrollSpeedValue = document.getElementById("scrollSpeedValue");
  const audioTickToggle = document.getElementById("audioTickToggle");
  const pwaTip = document.getElementById("pwaTip");
  const forgetPairBtn = document.getElementById("forgetPairBtn");

  // Pairing overlay elements
  const pairOverlay = document.getElementById("pairOverlay");
  const pairMessage = document.getElementById("pairMessage");
  const manualTokenInput = document.getElementById("manualTokenInput");
  const manualPairBtn = document.getElementById("manualPairBtn");
  const retryConnectBtn = document.getElementById("retryConnectBtn");

  // User preferences
  let hand = localStorage.getItem(STORAGE_KEYS.hand) === "left" ? "left" : "right";
  let edgeScrollMode = (() => {
    const v = localStorage.getItem(STORAGE_KEYS.edgeScroll);
    return v === "stealth" || v === "off" ? v : "full";
  })();
  let hideTopBarInTrackpad = localStorage.getItem(STORAGE_KEYS.hideTopBar) === "1";
  let sensitivity = clamp(parseFloat(localStorage.getItem(STORAGE_KEYS.sens) || "1.0") || 1.0, 0.5, 2.0);
  let scrollSpeed = clamp(parseFloat(localStorage.getItem(STORAGE_KEYS.scrollSpeed) || "1.0") || 1.0, 0.3, 2.0);
  let audioTickEnabled = localStorage.getItem(STORAGE_KEYS.audioTick) === "1";

  // Connection & session state
  let ws = null;
  let connected = false;
  let hostName = "Mac";
  let mode = "move"; // "move" | "drag"
  let reconnectAttempt = 0;
  let reconnectTimer = null;
  let heartbeatTimer = null;
  let flushTimer = null;
  let wakeLock = null;
  let pendingPairToken = extractPairTokenFromURL();

  // Coalesced single-slot delta queue & sub-pixel remainders
  let pendingMoveX = 0;
  let pendingMoveY = 0;
  let remMoveX = 0;
  let remMoveY = 0;
  let remScrollX = 0;
  let remScrollY = 0;

  // Mac-trackpad multi-touch state
  const activeTracks = new Map(); // touchId -> { lastX, lastY, startTime, lastTime, totalTravel, isPalm }
  let primaryTouchId = null;
  let secondaryTouchId = null;
  let isEdgeScrolling = false;
  let isTwoFingerGesture = false;
  let twoFingerStartTime = 0;
  let twoFingerDidScroll = false;
  let twoFingerMaxTravel = 0;
  let twoFingerMidX = 0;
  let twoFingerMidY = 0;
  let suppressSingleTapUntilAllUp = false;

  // Single-finger long-press right-click
  let longPressTimer = null;
  let longPressFired = false;

  // Mac-style Tap-and-Half drag (double-tap & slide)
  let lastSingleTapTime = 0;
  let lastSingleTapX = 0;
  let lastSingleTapY = 0;
  let armedForTapDrag = false;
  let isTapDragging = false;

  // Velocity & scroll inertia
  let smoothedSpeed = 0;
  let scrollVelX = 0;
  let scrollVelY = 0;
  let inertiaRAF = null;
  let hasInteractedOnce = false;
  let audioCtx = null;

  function clamp(v, lo, hi) {
    return Math.min(Math.max(v, lo), hi);
  }

  function isLandscape() {
    return window.innerWidth > window.innerHeight;
  }

  function extractPairTokenFromURL() {
    try {
      const url = new URL(window.location.href);
      const token = url.searchParams.get("pair");
      if (token) {
        url.searchParams.delete("pair");
        window.history.replaceState({}, "", url.pathname + url.search + url.hash);
        return token.trim();
      }
    } catch (_) {}
    return null;
  }

  function loadCredentials() {
    try {
      const raw = localStorage.getItem(STORAGE_KEYS.creds);
      if (!raw) return null;
      const parsed = JSON.parse(raw);
      if (parsed && typeof parsed.deviceId === "string" && typeof parsed.deviceToken === "string") {
        return parsed;
      }
    } catch (_) {}
    return null;
  }

  function saveCredentials(deviceId, deviceToken) {
    try {
      localStorage.setItem(STORAGE_KEYS.creds, JSON.stringify({ deviceId, deviceToken }));
    } catch (_) {}
  }

  function clearCredentials() {
    try {
      localStorage.removeItem(STORAGE_KEYS.creds);
    } catch (_) {}
  }

  function detectDeviceName() {
    const ua = navigator.userAgent || "";
    if (/iPhone/i.test(ua)) return "iPhone";
    if (/iPad/i.test(ua)) return "iPad";
    return "手机浏览器";
  }

  function playMicroTick(freq = 640, duration = 0.008) {
    if (!audioTickEnabled) return;
    try {
      if (!audioCtx) {
        const Ctx = window.AudioContext || window.webkitAudioContext;
        if (!Ctx) return;
        audioCtx = new Ctx();
      }
      if (audioCtx.state === "suspended") {
        audioCtx.resume();
      }
      const osc = audioCtx.createOscillator();
      const gain = audioCtx.createGain();
      osc.type = "sine";
      osc.frequency.setValueAtTime(freq, audioCtx.currentTime);
      gain.gain.setValueAtTime(0.055, audioCtx.currentTime);
      gain.gain.exponentialRampToValueAtTime(0.0001, audioCtx.currentTime + duration);
      osc.connect(gain);
      gain.connect(audioCtx.destination);
      osc.start();
      osc.stop(audioCtx.currentTime + duration);
    } catch (_) {}
  }

  async function requestWakeLock() {
    if (!("wakeLock" in navigator) || !navigator.wakeLock) return;
    try {
      if (wakeLock) return;
      wakeLock = await navigator.wakeLock.request("screen");
      wakeLock.addEventListener("release", () => { wakeLock = null; });
    } catch (_) {}
  }

  function releaseWakeLock() {
    if (wakeLock) {
      try { wakeLock.release(); } catch (_) {}
      wakeLock = null;
    }
  }

  function setStatus(state, text) {
    statusBtn.classList.remove("connected", "error");
    if (state === "connected") statusBtn.classList.add("connected");
    if (state === "error") statusBtn.classList.add("error");
    statusTextEl.textContent = text;
  }

  function setMode(nextMode) {
    mode = nextMode;
    body.setAttribute("data-mode", mode);
    if (dragReleasePill) dragReleasePill.classList.toggle("hidden", mode !== "drag");
    restartHeartbeat();
  }

  function applyHandPreference() {
    body.setAttribute("data-hand", hand);
    handLeftBtn.classList.toggle("active", hand === "left");
    handRightBtn.classList.toggle("active", hand === "right");
    if (edgeScrollTextEl) {
      edgeScrollTextEl.textContent = hand === "left" ? "左侧滑动屏幕" : "右侧滑动屏幕";
    }
  }

  function applyTopBarVisibility() {
    const hide = hideTopBarInTrackpad;
    if (topBarEl) topBarEl.classList.toggle("hidden", hide);
    if (revealTopBarRowEl) revealTopBarRowEl.classList.toggle("hidden", !hide);
    if (hideTopBarToggle) hideTopBarToggle.checked = hideTopBarInTrackpad;
  }

  function applyEdgeScrollMode() {
    body.setAttribute("data-edge-scroll", edgeScrollMode);
    if (edgeFullBtn) edgeFullBtn.classList.toggle("active", edgeScrollMode === "full");
    if (edgeStealthBtn) edgeStealthBtn.classList.toggle("active", edgeScrollMode === "stealth");
    if (edgeOffBtn) edgeOffBtn.classList.toggle("active", edgeScrollMode === "off");
    if (edgeScrollMode === "off" && isEdgeScrolling) {
      isEdgeScrolling = false;
      setEdgeScrollHighlight(false);
    }
  }

  function showPairOverlay(message) {
    pairMessage.textContent = message;
    pairOverlay.classList.remove("hidden");
  }

  function hidePairOverlay() {
    pairOverlay.classList.add("hidden");
  }

  function spawnRipple(clientX, clientY, isRightClick = false) {
    const rect = padEl.getBoundingClientRect();
    const el = document.createElement("div");
    el.className = isRightClick ? "tap-ripple right-click" : "tap-ripple";
    el.style.left = `${clientX - rect.left}px`;
    el.style.top = `${clientY - rect.top}px`;
    rippleLayerEl.appendChild(el);
    setTimeout(() => el.remove(), 300);
  }

  // --- Transport & Single-Slot Delta Coalescing ---

  function clearPendingMove() {
    pendingMoveX = 0;
    pendingMoveY = 0;
    remMoveX = 0;
    remMoveY = 0;
    if (flushTimer) {
      clearTimeout(flushTimer);
      flushTimer = null;
    }
  }

  function rawSend(obj) {
    if (!ws || ws.readyState !== WebSocket.OPEN) return false;
    try {
      ws.send(JSON.stringify(obj));
      return true;
    } catch (_) {
      return false;
    }
  }

  function flushPendingMoveNow() {
    if (!connected || !ws || ws.readyState !== WebSocket.OPEN) return;
    if (pendingMoveX === 0 && pendingMoveY === 0) return;

    if (ws.bufferedAmount > 4096) {
      if (!flushTimer) {
        flushTimer = setTimeout(() => {
          flushTimer = null;
          flushPendingMoveNow();
        }, 16);
      }
      return;
    }

    const dx = pendingMoveX;
    const dy = pendingMoveY;
    pendingMoveX = 0;
    pendingMoveY = 0;
    rawSend({ type: "move", dx, dy });
  }

  function queueMoveDelta(rawDX, rawDY) {
    remMoveX += rawDX;
    remMoveY += rawDY;
    const intX = Math.trunc(remMoveX);
    const intY = Math.trunc(remMoveY);
    if (intX === 0 && intY === 0) return;
    remMoveX -= intX;
    remMoveY -= intY;
    pendingMoveX += intX;
    pendingMoveY += intY;
    flushPendingMoveNow();
  }

  function sendOrderedAction(payload) {
    if (!connected) return;
    const dx = pendingMoveX;
    const dy = pendingMoveY;
    pendingMoveX = 0;
    pendingMoveY = 0;
    if (dx !== 0 || dy !== 0) {
      payload.dx = dx;
      payload.dy = dy;
    }
    rawSend(payload);
  }

  function sendScrollDelta(rawDX, rawDY) {
    if (!connected) return;
    remScrollX += rawDX;
    remScrollY += rawDY;
    const intX = Math.trunc(remScrollX);
    const intY = Math.trunc(remScrollY);
    if (intX === 0 && intY === 0) return;
    remScrollX -= intX;
    remScrollY -= intY;
    if (ws && ws.bufferedAmount <= 8192) {
      rawSend({ type: "scroll", dx: intX, dy: intY });
    }
  }

  function restartHeartbeat() {
    if (heartbeatTimer) {
      clearInterval(heartbeatTimer);
      heartbeatTimer = null;
    }
    if (!connected) return;
    const interval = mode === "drag" ? 100 : 1000;
    heartbeatTimer = setInterval(() => {
      if (connected && ws && ws.readyState === WebSocket.OPEN) {
        rawSend({ type: "ping", ts: Date.now() });
      }
    }, interval);
  }

  function scheduleReconnect() {
    if (reconnectTimer) return;
    const delays = [150, 300, 600, 1200, 2000];
    const delay = delays[Math.min(reconnectAttempt, delays.length - 1)];
    reconnectAttempt += 1;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connect();
    }, delay);
  }

  function connect() {
    if (reconnectTimer) {
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
    }
    if (ws) {
      try { ws.onclose = null; ws.onerror = null; ws.close(); } catch (_) {}
      ws = null;
    }

    const creds = loadCredentials();
    if (!pendingPairToken && !creds) {
      connected = false;
      setStatus("error", "未配对");
      showPairOverlay("请点击 Mac 顶部菜单栏的手标图标，用 iPhone 相机扫描二维码完成首次配对。");
      return;
    }

    const proto = window.location.protocol === "https:" ? "wss:" : "ws:";
    const wsURL = `${proto}//${window.location.host}/ws`;
    setStatus("connecting", "连接中...");

    const socket = new WebSocket(wsURL);
    ws = socket;

    socket.onopen = () => {
      clearPendingMove();
      if (pendingPairToken) {
        rawSend({ type: "pair", token: pendingPairToken, deviceName: detectDeviceName() });
      } else if (creds) {
        rawSend({
          type: "auth",
          deviceId: creds.deviceId,
          token: creds.deviceToken,
          deviceName: detectDeviceName()
        });
      }
    };

    socket.onmessage = (evt) => {
      let msg;
      try { msg = JSON.parse(evt.data); } catch (_) { return; }

      switch (msg.type) {
        case "paired":
          pendingPairToken = null;
          saveCredentials(msg.deviceId, msg.deviceToken);
          hostName = msg.hostName || "Mac";
          connected = true;
          reconnectAttempt = 0;
          hidePairOverlay();
          setMode("move");
          setStatus(msg.accessibilityGranted === false ? "error" : "connected", msg.accessibilityGranted === false ? "Mac 未开辅助功能" : hostName);
          requestWakeLock();
          break;

        case "ready":
          hostName = msg.hostName || "Mac";
          connected = true;
          reconnectAttempt = 0;
          hidePairOverlay();
          setMode(msg.dragging ? "drag" : "move");
          setStatus(msg.accessibilityGranted === false ? "error" : "connected", msg.accessibilityGranted === false ? "Mac 未开辅助功能" : hostName);
          requestWakeLock();
          break;

        case "state":
        case "pong":
          if (mode === "drag" && !msg.dragging) {
            setMode("move");
          }
          if (typeof msg.accessibilityGranted === "boolean") {
            setStatus(msg.accessibilityGranted ? "connected" : "error", msg.accessibilityGranted ? hostName : "Mac 未开辅助功能");
          }
          break;

        case "error":
          handleServerError(msg.code, msg.message);
          break;
      }
    };

    socket.onerror = () => {};

    socket.onclose = (evt) => {
      const wasConnected = connected;
      connected = false;
      cancelAllTouchTracking();
      clearPendingMove();
      if (mode === "drag") setMode("move");
      restartHeartbeat();

      if (evt.code === 4000 || evt.code === 4001) {
        setStatus("error", evt.code === 4001 ? "已被占用" : "已在别处重连");
        return;
      }
      if (!pairOverlay.classList.contains("hidden")) return;

      setStatus("connecting", wasConnected ? "重连中..." : "等待 Mac...");
      scheduleReconnect();
    };
  }

  function handleServerError(code, message) {
    if (code === "pair_invalid" || code === "auth_failed") {
      connected = false;
      pendingPairToken = null;
      if (code === "auth_failed") clearCredentials();
      setStatus("error", "需重新配对");
      showPairOverlay(message || "配对已失效，请在 Mac 菜单栏重新扫码配对。");
      return;
    }
    if (code === "occupied") {
      connected = false;
      setStatus("error", "已被占用");
      showPairOverlay(message || "当前已有另一台设备正在控制 Mac，请先在 Mac 菜单栏断开。");
    }
  }

  // --- Ballistic Auto-Precision Curve ---

  function computeThumbGain(speedPxPerSec) {
    let baseGain;
    if (speedPxPerSec <= 65) {
      const t = speedPxPerSec / 65;
      baseGain = 0.36 + 0.22 * (t * t);
    } else if (speedPxPerSec <= 340) {
      const t = (speedPxPerSec - 65) / 275;
      baseGain = 0.58 + 1.57 * Math.pow(t, 1.15);
    } else {
      const t = Math.min((speedPxPerSec - 340) / 560, 1.0);
      baseGain = 2.15 + 1.45 * Math.sqrt(t);
    }
    return baseGain * sensitivity;
  }

  // --- Palm Rejection & Right-Edge Single-Thumb Scroll Zone ---

  function isInEdgeScrollZone(touch) {
    if (edgeScrollMode === "off") return false;
    const rect = padEl.getBoundingClientRect();
    const relX = touch.clientX - rect.left;
    const relY = (touch.clientY - rect.top) / Math.max(rect.height, 1);
    const topRatio = isLandscape() ? 0.26 : 0.40;
    const inHoriz = hand === "left" ? relX <= 52 : relX >= rect.width - 52;
    return inHoriz && relY >= topRatio && relY <= 0.94;
  }

  function updateEdgeGlowY(clientY) {
    if (!edgeScrollZoneEl || !edgeScrollGlowEl) return;
    const zRect = edgeScrollZoneEl.getBoundingClientRect();
    const glowH = 46;
    const y = clamp(clientY - zRect.top - glowH / 2, 8, Math.max(8, zRect.height - glowH - 8));
    edgeScrollGlowEl.style.top = `${y}px`;
  }

  function setEdgeScrollHighlight(active) {
    if (edgeScrollZoneEl) edgeScrollZoneEl.classList.toggle("active", active);
  }

  function isPalmTouch(touch) {
    if (touch.radiusX > 44 || touch.radiusY > 44) return true;
    if (isInEdgeScrollZone(touch)) return false;
    if (isLandscape()) return false;
    const rect = padEl.getBoundingClientRect();
    const relX = (touch.clientX - rect.left) / Math.max(rect.width, 1);
    const relY = (touch.clientY - rect.top) / Math.max(rect.height, 1);
    if (relY > 0.88) {
      if (hand === "left" && relX < 0.14) return true;
      if (hand === "right" && edgeScrollMode === "off" && relX > 0.86) return true;
    }
    return false;
  }

  // --- Scroll Inertia (max 400ms) ---

  function stopScrollInertia() {
    if (inertiaRAF !== null) {
      cancelAnimationFrame(inertiaRAF);
      inertiaRAF = null;
    }
    remScrollX = 0;
    remScrollY = 0;
  }

  function computeScrollGain(speedPxPerSec) {
    let base;
    if (speedPxPerSec <= 140) {
      base = 0.48 + 0.14 * (speedPxPerSec / 140);
    } else if (speedPxPerSec <= 420) {
      base = 0.62 + 0.28 * ((speedPxPerSec - 140) / 280);
    } else {
      const t = Math.min((speedPxPerSec - 420) / 600, 1.0);
      base = 0.90 + 0.25 * Math.sqrt(t);
    }
    return base * scrollSpeed;
  }

  function startScrollInertia(vx, vy) {
    stopScrollInertia();
    if (Math.hypot(vx, vy) < 320) return;

    const startTime = performance.now();
    let prevTime = startTime;
    let curVX = clamp(vx, -1800, 1800);
    let curVY = clamp(vy, -1800, 1800);

    function step(now) {
      const elapsed = now - startTime;
      if (elapsed >= 320 || !connected) {
        inertiaRAF = null;
        return;
      }
      const dt = Math.min((now - prevTime) / 1000, 0.05);
      prevTime = now;

      const decay = Math.exp(-10.5 * dt);
      curVX *= decay;
      curVY *= decay;
      if (Math.hypot(curVX, curVY) < 60) {
        inertiaRAF = null;
        return;
      }

      sendScrollDelta(curVX * dt * 0.50 * scrollSpeed, curVY * dt * 0.50 * scrollSpeed);
      inertiaRAF = requestAnimationFrame(step);
    }

    inertiaRAF = requestAnimationFrame(step);
  }

  // --- Long-Press Right Click ---

  function cancelLongPressTimer() {
    if (longPressTimer !== null) {
      clearTimeout(longPressTimer);
      longPressTimer = null;
    }
  }

  function armLongPressTimer(touchId) {
    cancelLongPressTimer();
    longPressTimer = setTimeout(() => {
      longPressTimer = null;
      const track = activeTracks.get(touchId);
      if (
        primaryTouchId === touchId &&
        secondaryTouchId === null &&
        !isTwoFingerGesture &&
        !isTapDragging &&
        track &&
        !track.isPalm &&
        track.totalTravel < 10
      ) {
        longPressFired = true;
        sendOrderedAction({ type: "click", button: "right" });
        playMicroTick(540, 0.012);
        spawnRipple(track.lastX, track.lastY, true);
      }
    }, 420);
  }

  function cancelAllTouchTracking() {
    cancelLongPressTimer();
    stopScrollInertia();
    if (isTapDragging) {
      isTapDragging = false;
      sendOrderedAction({ type: "dragEnd" });
      setMode("move");
    }
    activeTracks.clear();
    primaryTouchId = null;
    secondaryTouchId = null;
    if (isEdgeScrolling) {
      isEdgeScrolling = false;
      setEdgeScrollHighlight(false);
    }
    isTwoFingerGesture = false;
    twoFingerDidScroll = false;
    suppressSingleTapUntilAllUp = false;
    longPressFired = false;
    armedForTapDrag = false;
  }

  // --- Mac-Trackpad Touch Handlers ---

  padEl.addEventListener("touchstart", (e) => {
    e.preventDefault();
    stopScrollInertia();

    if (!hasInteractedOnce) {
      hasInteractedOnce = true;
      padHintEl.classList.add("faded");
    }

    const now = performance.now();

    for (let i = 0; i < e.changedTouches.length; i++) {
      const t = e.changedTouches[i];
      const palm = isPalmTouch(t);
      const track = {
        lastX: t.clientX,
        lastY: t.clientY,
        startTime: now,
        lastTime: now,
        totalTravel: 0,
        isPalm: palm
      };
      activeTracks.set(t.identifier, track);
      if (palm) continue;

      if (primaryTouchId === null) {
        primaryTouchId = t.identifier;
        smoothedSpeed = 0;
        scrollVelX = 0;
        scrollVelY = 0;
        longPressFired = false;
        isTapDragging = false;

        if (mode === "move" && isInEdgeScrollZone(t)) {
          isEdgeScrolling = true;
          armedForTapDrag = false;
          updateEdgeGlowY(t.clientY);
          setEdgeScrollHighlight(true);
          continue;
        }
        isEdgeScrolling = false;

        const sinceLastTap = now - lastSingleTapTime;
        const tapDist = Math.hypot(t.clientX - lastSingleTapX, t.clientY - lastSingleTapY);
        armedForTapDrag = mode === "move" && !suppressSingleTapUntilAllUp && sinceLastTap > 0 && sinceLastTap <= 240 && tapDist <= 32;

        if (mode === "move" && !armedForTapDrag && !suppressSingleTapUntilAllUp) {
          armLongPressTimer(t.identifier);
        }
      } else if (secondaryTouchId === null && !isEdgeScrolling && !isTapDragging && mode !== "drag") {
        // Enter 2-finger mode (2-finger tap = right click, 2-finger slide = scroll)
        cancelLongPressTimer();
        armedForTapDrag = false;
        secondaryTouchId = t.identifier;
        isTwoFingerGesture = true;
        twoFingerStartTime = now;
        twoFingerDidScroll = false;
        twoFingerMaxTravel = 0;
        const pTrack = activeTracks.get(primaryTouchId);
        twoFingerMidX = pTrack ? (pTrack.lastX + t.clientX) * 0.5 : t.clientX;
        twoFingerMidY = pTrack ? (pTrack.lastY + t.clientY) * 0.5 : t.clientY;
        suppressSingleTapUntilAllUp = true;
        scrollVelX = 0;
        scrollVelY = 0;
        longPressFired = false;
      }
    }
  }, { passive: false });

  padEl.addEventListener("touchmove", (e) => {
    e.preventDefault();
    const now = performance.now();

    if (isTwoFingerGesture && primaryTouchId !== null && secondaryTouchId !== null) {
      let sumDX = 0;
      let sumDY = 0;
      let count = 0;
      let lastDT = 0.008;

      for (let i = 0; i < e.changedTouches.length; i++) {
        const t = e.changedTouches[i];
        if (t.identifier !== primaryTouchId && t.identifier !== secondaryTouchId) continue;
        const track = activeTracks.get(t.identifier);
        if (!track) continue;
        const dx = t.clientX - track.lastX;
        const dy = t.clientY - track.lastY;
        lastDT = Math.max((now - track.lastTime) / 1000, 0.004);
        track.lastX = t.clientX;
        track.lastY = t.clientY;
        track.lastTime = now;
        track.totalTravel += Math.hypot(dx, dy);
        twoFingerMaxTravel = Math.max(twoFingerMaxTravel, track.totalTravel);
        sumDX += dx;
        sumDY += dy;
        count += 1;
      }

      const pTrack = activeTracks.get(primaryTouchId);
      const sTrack = activeTracks.get(secondaryTouchId);
      if (pTrack && sTrack) {
        twoFingerMidX = (pTrack.lastX + sTrack.lastX) * 0.5;
        twoFingerMidY = (pTrack.lastY + sTrack.lastY) * 0.5;
      }

      if (count > 0) {
        if (!twoFingerDidScroll && twoFingerMaxTravel >= 6.5) {
          twoFingerDidScroll = true;
        }
        if (twoFingerDidScroll) {
          const avgDX = sumDX / count;
          const avgDY = sumDY / count;
          const useX = Math.abs(avgDX) > Math.abs(avgDY) * 0.65 ? avgDX : 0;
          const useY = Math.abs(avgDY) > Math.abs(avgDX) * 0.65 ? avgDY : 0;
          scrollVelX = scrollVelX * 0.60 + (useX / lastDT) * 0.40;
          scrollVelY = scrollVelY * 0.60 + (useY / lastDT) * 0.40;
          const scale = computeScrollGain(Math.hypot(scrollVelX, scrollVelY));
          sendScrollDelta(useX * scale, useY * scale);
        }
      }
      return;
    }

    if (primaryTouchId === null || longPressFired) return;
    for (let i = 0; i < e.changedTouches.length; i++) {
      const t = e.changedTouches[i];
      if (t.identifier !== primaryTouchId) continue;
      const track = activeTracks.get(primaryTouchId);
      if (!track || track.isPalm) return;

      const dt = Math.max((now - track.lastTime) / 1000, 0.004);
      const dx = t.clientX - track.lastX;
      const dy = t.clientY - track.lastY;
      track.lastX = t.clientX;
      track.lastY = t.clientY;
      track.lastTime = now;

      const dist = Math.hypot(dx, dy);
      track.totalTravel += dist;

      if (isEdgeScrolling) {
        updateEdgeGlowY(t.clientY);
        scrollVelY = scrollVelY * 0.60 + (dy / dt) * 0.40;
        const scale = computeScrollGain(Math.abs(scrollVelY));
        sendScrollDelta(0, dy * scale);
        return;
      }

      if (track.totalTravel >= 10) {
        cancelLongPressTimer();
      }

      if (armedForTapDrag && !isTapDragging && track.totalTravel >= 7) {
        isTapDragging = true;
        armedForTapDrag = false;
        sendOrderedAction({ type: "dragStart" });
        setMode("drag");
        playMicroTick(840, 0.012);
      }

      const instSpeed = dist / dt;
      smoothedSpeed = smoothedSpeed * 0.55 + instSpeed * 0.45;
      const gain = computeThumbGain(smoothedSpeed);
      queueMoveDelta(dx * gain, dy * gain);
    }
  }, { passive: false });

  padEl.addEventListener("touchend", (e) => {
    e.preventDefault();
    const now = performance.now();

    for (let i = 0; i < e.changedTouches.length; i++) {
      const t = e.changedTouches[i];
      const id = t.identifier;
      const track = activeTracks.get(id);
      activeTracks.delete(id);

      if (isTwoFingerGesture && (id === primaryTouchId || id === secondaryTouchId)) {
        const dur = now - twoFingerStartTime;
        if (id === secondaryTouchId) {
          secondaryTouchId = null;
        } else if (id === primaryTouchId) {
          primaryTouchId = secondaryTouchId;
          secondaryTouchId = null;
        }

        if (secondaryTouchId === null) {
          if (twoFingerDidScroll) {
            if (track && (now - track.lastTime) < 80) {
              startScrollInertia(scrollVelX, scrollVelY);
            }
          } else if (twoFingerMaxTravel < 14 && dur <= 300) {
            sendOrderedAction({ type: "click", button: "right" });
            playMicroTick(540, 0.012);
            spawnRipple(twoFingerMidX, twoFingerMidY, true);
          }
          isTwoFingerGesture = false;
          twoFingerDidScroll = false;
          if (primaryTouchId === null) suppressSingleTapUntilAllUp = false;
        }
        continue;
      }

      if (id === primaryTouchId) {
        cancelLongPressTimer();
        primaryTouchId = null;

        if (isEdgeScrolling) {
          isEdgeScrolling = false;
          setEdgeScrollHighlight(false);
          if (track && (now - track.lastTime) < 80) {
            startScrollInertia(0, scrollVelY);
          }
          if (activeTracks.size === 0) suppressSingleTapUntilAllUp = false;
          continue;
        }

        if (isTapDragging) {
          isTapDragging = false;
          armedForTapDrag = false;
          sendOrderedAction({ type: "dragEnd" });
          setMode("move");
          playMicroTick(420);
          if (activeTracks.size === 0) suppressSingleTapUntilAllUp = false;
          continue;
        }

        const wasLongPress = longPressFired;
        const wasSuppressed = suppressSingleTapUntilAllUp;
        longPressFired = false;
        armedForTapDrag = false;
        if (activeTracks.size === 0) suppressSingleTapUntilAllUp = false;

        if (track && !track.isPalm && !wasLongPress && !wasSuppressed) {
          const duration = now - track.startTime;
          if (mode === "move" && track.totalTravel < 9 && duration < 240) {
            lastSingleTapTime = now;
            lastSingleTapX = t.clientX;
            lastSingleTapY = t.clientY;
            sendOrderedAction({ type: "click", button: "left" });
            spawnRipple(t.clientX, t.clientY, false);
          }
        }
      }
    }

    if (activeTracks.size === 0) {
      suppressSingleTapUntilAllUp = false;
      isTwoFingerGesture = false;
    }
  }, { passive: false });

  padEl.addEventListener("touchcancel", (e) => {
    e.preventDefault();
    cancelAllTouchTracking();
  }, { passive: false });

  // --- Top Bar Buttons ---

  function bindTapButton(btn, onTap) {
    let tid = null;
    let sx = 0, sy = 0, st = 0;

    btn.addEventListener("touchstart", (e) => {
      e.preventDefault();
      if (primaryTouchId !== null || tid !== null) return;
      const t = e.changedTouches[0];
      if (!t) return;
      tid = t.identifier;
      sx = t.clientX;
      sy = t.clientY;
      st = performance.now();
    }, { passive: false });

    btn.addEventListener("touchend", (e) => {
      e.preventDefault();
      if (tid === null) return;
      for (let i = 0; i < e.changedTouches.length; i++) {
        const t = e.changedTouches[i];
        if (t.identifier !== tid) continue;
        tid = null;
        if (primaryTouchId !== null) return;
        if (Math.hypot(t.clientX - sx, t.clientY - sy) < 12 && performance.now() - st < 320) {
          onTap();
        }
        return;
      }
    }, { passive: false });

    btn.addEventListener("touchcancel", (e) => {
      e.preventDefault();
      tid = null;
    }, { passive: false });

    btn.addEventListener("click", (e) => {
      if (e.detail === 0 || !("ontouchstart" in window)) onTap();
    });
  }

  if (dragReleasePill) {
    bindTapButton(dragReleasePill, () => {
      if (mode === "drag") {
        sendOrderedAction({ type: "dragEnd" });
        setMode("move");
        playMicroTick(420);
      }
    });
  }

  // --- Settings Sheet ---

  function openSettings() {
    sensSlider.value = String(sensitivity);
    sensValue.textContent = `${sensitivity.toFixed(1)}×`;
    scrollSpeedSlider.value = String(scrollSpeed);
    scrollSpeedValue.textContent = `${scrollSpeed.toFixed(1)}×`;
    audioTickToggle.checked = audioTickEnabled;
    if (hideTopBarToggle) hideTopBarToggle.checked = hideTopBarInTrackpad;

    const isStandalone = window.navigator.standalone === true || window.matchMedia("(display-mode: standalone)").matches;
    pwaTip.classList.toggle("hidden", isStandalone);
    settingsModal.classList.remove("hidden");
  }

  function closeSettings() {
    settingsModal.classList.add("hidden");
  }

  settingsBtn.addEventListener("click", openSettings);
  statusBtn.addEventListener("click", () => {
    if (!connected) connect();
    else openSettings();
  });
  closeSettingsBtn.addEventListener("click", closeSettings);
  settingsBackdrop.addEventListener("click", closeSettings);

  handLeftBtn.addEventListener("click", () => {
    hand = "left";
    localStorage.setItem(STORAGE_KEYS.hand, hand);
    applyHandPreference();
  });

  handRightBtn.addEventListener("click", () => {
    hand = "right";
    localStorage.setItem(STORAGE_KEYS.hand, hand);
    applyHandPreference();
  });

  if (edgeFullBtn) {
    edgeFullBtn.addEventListener("click", () => {
      edgeScrollMode = "full";
      localStorage.setItem(STORAGE_KEYS.edgeScroll, edgeScrollMode);
      applyEdgeScrollMode();
    });
  }
  if (edgeStealthBtn) {
    edgeStealthBtn.addEventListener("click", () => {
      edgeScrollMode = "stealth";
      localStorage.setItem(STORAGE_KEYS.edgeScroll, edgeScrollMode);
      applyEdgeScrollMode();
    });
  }
  if (edgeOffBtn) {
    edgeOffBtn.addEventListener("click", () => {
      edgeScrollMode = "off";
      localStorage.setItem(STORAGE_KEYS.edgeScroll, edgeScrollMode);
      applyEdgeScrollMode();
    });
  }

  sensSlider.addEventListener("input", () => {
    sensitivity = parseFloat(sensSlider.value) || 1.0;
    sensValue.textContent = `${sensitivity.toFixed(1)}×`;
    localStorage.setItem(STORAGE_KEYS.sens, String(sensitivity));
  });

  scrollSpeedSlider.addEventListener("input", () => {
    scrollSpeed = parseFloat(scrollSpeedSlider.value) || 1.0;
    scrollSpeedValue.textContent = `${scrollSpeed.toFixed(1)}×`;
    localStorage.setItem(STORAGE_KEYS.scrollSpeed, String(scrollSpeed));
  });

  if (hideTopBarToggle) {
    hideTopBarToggle.addEventListener("change", () => {
      hideTopBarInTrackpad = hideTopBarToggle.checked;
      localStorage.setItem(STORAGE_KEYS.hideTopBar, hideTopBarInTrackpad ? "1" : "0");
      applyTopBarVisibility();
    });
  }

  if (revealTopBarBtn) {
    revealTopBarBtn.addEventListener("click", () => {
      hideTopBarInTrackpad = false;
      localStorage.setItem(STORAGE_KEYS.hideTopBar, "0");
      applyTopBarVisibility();
    });
  }

  audioTickToggle.addEventListener("change", () => {
    audioTickEnabled = audioTickToggle.checked;
    localStorage.setItem(STORAGE_KEYS.audioTick, audioTickEnabled ? "1" : "0");
    if (audioTickEnabled) playMicroTick(660);
  });

  forgetPairBtn.addEventListener("click", () => {
    clearCredentials();
    pendingPairToken = null;
    closeSettings();
    if (ws) { try { ws.close(); } catch (_) {} }
    showPairOverlay("已清除本机配对凭证，请用 iPhone 相机重新扫描 Mac 菜单栏二维码。");
  });

  // --- Pairing Overlay ---

  manualPairBtn.addEventListener("click", () => {
    let raw = (manualTokenInput.value || "").trim();
    if (!raw) return;
    try {
      if (raw.includes("pair=")) {
        const parsed = new URL(raw);
        raw = parsed.searchParams.get("pair") || raw;
      }
    } catch (_) {
      const m = raw.match(/pair=([^&\s]+)/);
      if (m) raw = m[1];
    }
    pendingPairToken = raw.trim();
    manualTokenInput.value = "";
    hidePairOverlay();
    connect();
  });

  retryConnectBtn.addEventListener("click", () => {
    hidePairOverlay();
    connect();
  });

  // --- Lifecycle Safety ---

  function emergencyReleaseLocalDrag() {
    cancelAllTouchTracking();
    if (mode === "drag") {
      sendOrderedAction({ type: "dragEnd" });
      setMode("move");
    }
    clearPendingMove();
  }

  document.addEventListener("visibilitychange", () => {
    if (document.hidden) {
      emergencyReleaseLocalDrag();
      releaseWakeLock();
    } else {
      if (connected) requestWakeLock();
      else connect();
    }
  });

  window.addEventListener("pagehide", () => {
    emergencyReleaseLocalDrag();
    releaseWakeLock();
  });

  window.addEventListener("resize", () => {
    cancelAllTouchTracking();
    clearPendingMove();
  });

  window.addEventListener("orientationchange", () => {
    cancelAllTouchTracking();
    clearPendingMove();
  });

  document.addEventListener("gesturestart", (e) => e.preventDefault(), { passive: false });
  document.addEventListener("gesturechange", (e) => e.preventDefault(), { passive: false });
  document.addEventListener("gestureend", (e) => e.preventDefault(), { passive: false });

  applyHandPreference();
  applyEdgeScrollMode();
  applyTopBarVisibility();
  setMode("move");
  connect();
})();
