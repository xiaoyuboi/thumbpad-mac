(() => {
  "use strict";

  const STORAGE_KEYS = {
    creds: "thumbpad.credentials.v1",
    hand: "thumbpad.hand.v1",
    sens: "thumbpad.sensitivity.v1",
    scrollSpeed: "thumbpad.scrollSpeed.v1",
    audioTick: "thumbpad.audioTick.v1",
    tab: "thumbpad.tab.v1",
    deck: "thumbpad.consoleDeck.v1",
    edgeScroll: "thumbpad.edgeScroll.v1",
    hideTopBar: "thumbpad.hideTopBar.v1"
  };

  // DOM elements
  const body = document.body;
  const padEl = document.getElementById("pad");
  const consoleViewEl = document.getElementById("consoleView");
  const consoleHintTextEl = document.getElementById("consoleHintText");
  const tabTrackpadBtn = document.getElementById("tabTrackpadBtn");
  const tabConsoleBtn = document.getElementById("tabConsoleBtn");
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
  const resetDeckBtn = document.getElementById("resetDeckBtn");

  // Console & Unified Button Modal elements
  const shortcutGridEl = document.getElementById("shortcutGrid");
  const editShortcutsBtn = document.getElementById("editShortcutsBtn");
  const addShortcutBtn = document.getElementById("addShortcutBtn");
  const shortcutModal = document.getElementById("shortcutModal");
  const shortcutBackdrop = document.getElementById("shortcutBackdrop");
  const shortcutModalTitle = document.getElementById("shortcutModalTitle");
  const closeShortcutModalBtn = document.getElementById("closeShortcutModalBtn");
  const btnTypeShortcut = document.getElementById("btnTypeShortcut");
  const btnTypeSystem = document.getElementById("btnTypeSystem");
  const scNameInput = document.getElementById("scNameInput");
  const systemPresetRow = document.getElementById("systemPresetRow");
  const scPresetSelect = document.getElementById("scPresetSelect");
  const shortcutFieldsGroup = document.getElementById("shortcutFieldsGroup");
  const scKeySelect = document.getElementById("scKeySelect");
  const scEmojiInput = document.getElementById("scEmojiInput");
  const scNoIconBtn = document.getElementById("scNoIconBtn");
  const scIconGrid = document.getElementById("scIconGrid");
  const saveShortcutBtn = document.getElementById("saveShortcutBtn");
  const deleteShortcutBtn = document.getElementById("deleteShortcutBtn");
  const reorderRow = document.getElementById("reorderRow");
  const moveLeftBtn = document.getElementById("moveLeftBtn");
  const moveRightBtn = document.getElementById("moveRightBtn");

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
    const hide = hideTopBarInTrackpad && activeTab === "trackpad";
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
          setStatus("connected", hostName);
          requestWakeLock();
          break;

        case "ready":
          hostName = msg.hostName || "Mac";
          connected = true;
          reconnectAttempt = 0;
          hidePairOverlay();
          setMode(msg.dragging ? "drag" : "move");
          setStatus("connected", hostName);
          requestWakeLock();
          break;

        case "state":
        case "pong":
          if (mode === "drag" && !msg.dragging) {
            setMode("move");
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

  // --- 2-Mode Switcher (触控板 | 控制台) & Unified Replaceable Console Deck ---

  let activeTab = localStorage.getItem(STORAGE_KEYS.tab) === "console" ? "console" : "trackpad";
  let isEditingShortcuts = false;
  let editingShortcutId = null;
  let modalType = "shortcut"; // "shortcut" | "system"
  let modalMods = new Set(["ctrl"]);
  let modalIcon = ""; // "" (none), "svg:<key>", or emoji string

  // Built-in offline royalty-free geometric stroke SVG paths (24x24 viewBox)
  const SVG_ICONS = {
    copy: '<rect x="9" y="9" width="13" height="13" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
    paste: '<rect x="8" y="2" width="8" height="4" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>',
    scissors: '<circle cx="6" cy="6" r="3"/><circle cx="6" cy="18" r="3"/><path d="M20 4 8.12 15.88M14.47 14.48 20 20M8.12 8.12 12 12"/>',
    undo: '<path d="M3 7v6h6"/><path d="M21 17a9 9 0 0 0-9-9 9 9 0 0 0-6 2.3L3 13"/>',
    redo: '<path d="M21 7v6h-6"/><path d="M3 17a9 9 0 0 1 9-9 9 9 0 0 1 6 2.3L21 13"/>',
    search: '<circle cx="11" cy="11" r="8"/><path d="m21 21-4.3-4.3"/>',
    trash: '<path d="M3 6h18"/><path d="M8 6V4h8v2"/><path d="M19 6v14a2 2 0 0 1-2 2H7a2 2 0 0 1-2-2V6"/>',
    save: '<path d="M19 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h11l5 5v11a2 2 0 0 1-2 2z"/><path d="M17 21v-8H7v8M7 3v5h8"/>',
    refresh: '<path d="M21 12a9 9 0 1 1-2.64-6.36L21 8"/><path d="M21 3v5h-5"/>',
    close: '<circle cx="12" cy="12" r="10"/><path d="m15 9-6 6M9 9l6 6"/>',
    terminal: '<path d="m4 17 6-6-6-6"/><path d="M12 19h8"/>',
    code: '<path d="m16 18 6-6-6-6M8 6l-6 6 6 6"/>',
    bolt: '<path d="M13 2 3 14h9l-1 8 10-12h-9l1-8z"/>',
    lock: '<rect x="3" y="11" width="18" height="11" rx="2"/><path d="M7 11V7a5 5 0 0 1 10 0v4"/>',
    camera: '<path d="M14.5 4h-5L7 7H4a2 2 0 0 0-2 2v9a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2V9a2 2 0 0 0-2-2h-3l-2.5-3z"/><circle cx="12" cy="13" r="3"/>',
    fullscreen: '<path d="M8 3H5a2 2 0 0 0-2 2v3M21 8V5a2 2 0 0 0-2-2h-3M3 16v3a2 2 0 0 0 2 2h3M16 21h3a2 2 0 0 0 2-2v-3"/>',
    minimize: '<path d="M8 3v3a2 2 0 0 1-2 2H3M21 8h-3a2 2 0 0 1-2-2V3M3 16h3a2 2 0 0 1 2 2v3M16 21v-3a2 2 0 0 1 2-2h3"/>',
    play: '<polygon points="6 3 20 12 6 21 6 3"/>',
    prev: '<polygon points="19 20 9 12 19 4 19 20"/><line x1="5" y1="19" x2="5" y2="5"/>',
    next: '<polygon points="5 4 15 12 5 20 5 4"/><line x1="19" y1="5" x2="19" y2="19"/>',
    volup: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.5 8.5a5 5 0 0 1 0 7M19 5a9 9 0 0 1 0 14"/>',
    voldn: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="M15.5 8.5a5 5 0 0 1 0 7"/>',
    mute: '<polygon points="11 5 6 9 2 9 2 15 6 15 11 19 11 5"/><path d="m22 9-6 6M16 9l6 6"/>',
    sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>',
    moon: '<path d="M12 3a6 6 0 0 0 9 9 9 9 0 1 1-9-9Z"/>',
    target: '<circle cx="12" cy="12" r="8"/><circle cx="12" cy="12" r="2"/>',
    globe: '<circle cx="12" cy="12" r="10"/><path d="M2 12h20M12 2a15 15 0 0 1 0 20M12 2a15 15 0 0 0 0 20"/>',
    star: '<polygon points="12 2 15.09 8.26 22 9.27 17 14.14 18.18 21.02 12 17.77 5.82 21.02 7 14.14 2 9.27 8.91 8.26 12 2"/>',
    heart: '<path d="M19 14c1.49-1.46 3-3.21 3-5.5A5.5 5.5 0 0 0 16.5 3c-1.76 0-3 .5-4.5 2-1.5-1.5-2.74-2-4.5-2A5.5 5.5 0 0 0 2 8.5c0 2.3 1.5 4.05 3 5.5l7 7Z"/>',
    mic: '<path d="M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3Z"/><path d="M19 10v2a7 7 0 0 1-14 0v-2M12 19v3"/>'
  };

  const QUICK_EMOJIS = ["🎬", "🎵", "📸", "🔒", "⚡️", "💻", "📋", "✂️", "↩️", "❌", "🔍", "🌙"];

  const PRESET_DEFAULT_ICON = {
    playPause: "svg:play", prevTrack: "svg:prev", nextTrack: "svg:next",
    volumeDown: "svg:voldn", volumeUp: "svg:volup", mute: "svg:mute",
    brightnessDown: "svg:sun", brightnessUp: "svg:sun", findCursor: "svg:target"
  };

  function makeIconHTML(iconSpec) {
    if (!iconSpec) return "";
    if (iconSpec.startsWith("svg:")) {
      const paths = SVG_ICONS[iconSpec.slice(4)];
      if (paths) return `<svg viewBox="0 0 24 24">${paths}</svg>`;
      return "";
    }
    return iconSpec;
  }

  function renderIconPicker() {
    if (!scIconGrid) return;
    scIconGrid.innerHTML = "";
    const items = [
      ...Object.keys(SVG_ICONS).map((k) => `svg:${k}`),
      ...QUICK_EMOJIS
    ];
    items.forEach((spec) => {
      const b = document.createElement("button");
      b.type = "button";
      b.className = `icon-pick-btn ${modalIcon === spec ? "active" : ""}`;
      if (spec.startsWith("svg:")) b.innerHTML = makeIconHTML(spec);
      else b.textContent = spec;
      b.addEventListener("click", () => {
        modalIcon = spec;
        if (scEmojiInput) scEmojiInput.value = spec.startsWith("svg:") ? "" : spec;
        renderIconPicker();
      });
      scIconGrid.appendChild(b);
    });
  }

  if (scEmojiInput) {
    scEmojiInput.addEventListener("input", () => {
      const v = (scEmojiInput.value || "").trim();
      if (v) {
        modalIcon = Array.from(v)[0];
        renderIconPicker();
      }
    });
  }
  if (scNoIconBtn) {
    scNoIconBtn.addEventListener("click", () => {
      modalIcon = "";
      if (scEmojiInput) scEmojiInput.value = "";
      renderIconPicker();
    });
  }

  const DEFAULT_DECK = [
    { id: "sys-prev", name: "上一曲", kind: "system", preset: "prevTrack", icon: "svg:prev" },
    { id: "sys-play", name: "播放/暂停", kind: "system", preset: "playPause", icon: "svg:play" },
    { id: "sys-next", name: "下一曲", kind: "system", preset: "nextTrack", icon: "svg:next" },
    { id: "sys-voldn", name: "音量 −", kind: "system", preset: "volumeDown", icon: "svg:voldn" },
    { id: "sys-mute", name: "静音", kind: "system", preset: "mute", icon: "svg:mute" },
    { id: "sys-volup", name: "音量 +", kind: "system", preset: "volumeUp", icon: "svg:volup" },
    { id: "sys-brdn", name: "亮度 −", kind: "system", preset: "brightnessDown", icon: "svg:sun" },
    { id: "sys-brup", name: "亮度 +", kind: "system", preset: "brightnessUp", icon: "svg:sun" },
    { id: "sys-find", name: "找光标", kind: "system", preset: "findCursor", icon: "svg:target" },
    { id: "sc-copy", name: "复制", kind: "shortcut", key: "c", modifiers: ["cmd"], icon: "svg:copy" },
    { id: "sc-paste", name: "粘贴", kind: "shortcut", key: "v", modifiers: ["cmd"], icon: "svg:paste" },
    { id: "sc-undo", name: "撤销", kind: "shortcut", key: "z", modifiers: ["cmd"], icon: "svg:undo" },
    { id: "sc-ctrlc", name: "终端中断", kind: "shortcut", key: "c", modifiers: ["ctrl"], icon: "svg:terminal" },
    { id: "sc-esc", name: "退出全屏", kind: "shortcut", key: "escape", modifiers: [], icon: "svg:minimize" },
    { id: "sc-close", name: "关标签", kind: "shortcut", key: "w", modifiers: ["cmd"], icon: "svg:close" }
  ];

  const MOD_SYMBOLS = { ctrl: "⌃", opt: "⌥", shift: "⇧", cmd: "⌘" };
  const KEY_OPTIONS = [
    ["space", "Space"], ["return", "Return (↵)"], ["escape", "Esc"], ["tab", "Tab"],
    ["delete", "Backspace (⌫)"], ["up", "↑"], ["down", "↓"], ["left", "←"], ["right", "→"],
    ..."abcdefghijklmnopqrstuvwxyz".split("").map((c) => [c, c.toUpperCase()]),
    ..."1234567890".split("").map((c) => [c, c]),
    ...Array.from({ length: 12 }, (_, i) => [`f${i + 1}`, `F${i + 1}`])
  ];

  KEY_OPTIONS.forEach(([val, label]) => {
    const opt = document.createElement("option");
    opt.value = val;
    opt.textContent = label;
    scKeySelect.appendChild(opt);
  });

  function loadDeck() {
    try {
      const raw = localStorage.getItem(STORAGE_KEYS.deck);
      if (raw) {
        const arr = JSON.parse(raw);
        if (Array.isArray(arr)) return arr;
      }
    } catch (_) {}
    return DEFAULT_DECK.map((x) => ({ ...x }));
  }

  let deckButtons = loadDeck();

  function saveDeck() {
    try { localStorage.setItem(STORAGE_KEYS.deck, JSON.stringify(deckButtons)); } catch (_) {}
  }

  function formatCombo(sc) {
    const order = ["ctrl", "opt", "shift", "cmd"];
    const mods = order.filter((m) => (sc.modifiers || []).includes(m)).map((m) => MOD_SYMBOLS[m]).join(" ");
    const keyText = sc.key === "escape" ? "Esc" : sc.key === "space" ? "Space" : sc.key === "return" ? "↵" : (sc.key || "").toUpperCase();
    return mods ? `${mods} ${keyText}` : keyText;
  }

  function renderShortcuts() {
    shortcutGridEl.innerHTML = "";
    deckButtons.forEach((btn) => {
      const card = document.createElement("button");
      card.type = "button";
      const isBright = btn.kind === "system" && (btn.preset === "brightnessUp" || btn.preset === "brightnessDown");
      card.className = `sc-card ${btn.kind === "shortcut" ? "kind-shortcut" : ""} ${isBright ? "kind-bright" : ""} ${isEditingShortcuts ? "editing" : ""}`;

      const resolvedIcon = btn.icon !== undefined ? btn.icon : (btn.kind === "system" ? (PRESET_DEFAULT_ICON[btn.preset] || "") : "");
      if (resolvedIcon) {
        const iconEl = document.createElement("span");
        iconEl.className = "sc-icon";
        if (resolvedIcon.startsWith("svg:")) iconEl.innerHTML = makeIconHTML(resolvedIcon);
        else iconEl.textContent = resolvedIcon;
        card.appendChild(iconEl);
      }

      const nameEl = document.createElement("span");
      nameEl.className = "sc-name";
      nameEl.textContent = btn.name;
      card.appendChild(nameEl);

      if (btn.kind === "shortcut") {
        const comboEl = document.createElement("span");
        comboEl.className = "sc-combo";
        comboEl.textContent = formatCombo(btn);
        card.appendChild(comboEl);
      }

      if (isEditingShortcuts) {
        const mark = document.createElement("span");
        mark.className = "sc-edit-mark";
        mark.textContent = "✎";
        card.appendChild(mark);
      }

      card.addEventListener("click", () => {
        if (isEditingShortcuts) {
          openShortcutModal(btn);
          return;
        }
        card.classList.add("pressed");
        setTimeout(() => card.classList.remove("pressed"), 140);
        if (!connected) return;
        if (btn.kind === "system") {
          if (btn.preset === "findCursor") rawSend({ type: "findCursor" });
          else rawSend({ type: "media", action: btn.preset });
        } else {
          rawSend({ type: "shortcut", key: btn.key, modifiers: btn.modifiers || [], label: btn.name });
        }
        playMicroTick(640);
      });
      shortcutGridEl.appendChild(card);
    });
  }

  function syncModalTypeUI() {
    btnTypeShortcut.classList.toggle("active", modalType === "shortcut");
    btnTypeSystem.classList.toggle("active", modalType === "system");
    systemPresetRow.classList.toggle("hidden", modalType !== "system");
    shortcutFieldsGroup.classList.toggle("hidden", modalType !== "shortcut");
  }

  function syncModButtons() {
    document.querySelectorAll(".mod-btn").forEach((b) => {
      b.classList.toggle("active", modalMods.has(b.getAttribute("data-mod")));
    });
  }

  btnTypeShortcut.addEventListener("click", () => { modalType = "shortcut"; syncModalTypeUI(); });
  btnTypeSystem.addEventListener("click", () => { modalType = "system"; syncModalTypeUI(); });

  document.querySelectorAll(".mod-btn").forEach((b) => {
    b.addEventListener("click", () => {
      const m = b.getAttribute("data-mod");
      if (modalMods.has(m)) modalMods.delete(m);
      else modalMods.add(m);
      syncModButtons();
    });
  });

  function openShortcutModal(existing) {
    editingShortcutId = existing ? existing.id : null;
    shortcutModalTitle.textContent = existing ? "替换 / 编辑按键" : "新增控制台按键";
    scNameInput.value = existing ? existing.name : "";
    modalType = existing ? existing.kind : "shortcut";
    scPresetSelect.value = existing && existing.kind === "system" ? existing.preset : "playPause";
    modalMods = new Set(existing && existing.kind === "shortcut" ? (existing.modifiers || []) : ["ctrl"]);
    scKeySelect.value = existing && existing.kind === "shortcut" ? existing.key : "c";
    modalIcon = existing
      ? (existing.icon !== undefined ? existing.icon : (existing.kind === "system" ? (PRESET_DEFAULT_ICON[existing.preset] || "") : ""))
      : "svg:bolt";
    if (scEmojiInput) scEmojiInput.value = modalIcon && !modalIcon.startsWith("svg:") ? modalIcon : "";
    deleteShortcutBtn.classList.toggle("hidden", !existing);
    if (reorderRow) {
      reorderRow.classList.toggle("hidden", !existing);
      if (existing) {
        const idx = deckButtons.findIndex((x) => x.id === existing.id);
        if (moveLeftBtn) moveLeftBtn.disabled = idx <= 0;
        if (moveRightBtn) moveRightBtn.disabled = idx < 0 || idx >= deckButtons.length - 1;
      }
    }
    syncModalTypeUI();
    syncModButtons();
    renderIconPicker();
    shortcutModal.classList.remove("hidden");
  }

  function closeShortcutModal() {
    shortcutModal.classList.add("hidden");
  }

  editShortcutsBtn.addEventListener("click", () => {
    isEditingShortcuts = !isEditingShortcuts;
    editShortcutsBtn.textContent = isEditingShortcuts ? "完成" : "编辑/替换";
    if (consoleHintTextEl) {
      consoleHintTextEl.textContent = isEditingShortcuts ? "点任意按键即可替换、编辑或删除" : "点「编辑/替换」可替换任意预设键";
    }
    renderShortcuts();
  });
  addShortcutBtn.addEventListener("click", () => openShortcutModal(null));
  closeShortcutModalBtn.addEventListener("click", closeShortcutModal);
  shortcutBackdrop.addEventListener("click", closeShortcutModal);

  saveShortcutBtn.addEventListener("click", () => {
    let item;
    if (modalType === "system") {
      const preset = scPresetSelect.value || "playPause";
      const fallbackName = scPresetSelect.options[scPresetSelect.selectedIndex]?.textContent?.replace(/^[^\s]+\s+/, "") || "系统控制";
      const name = (scNameInput.value || "").trim() || fallbackName;
      item = { id: editingShortcutId || `sys-${Date.now()}`, name, kind: "system", preset, icon: modalIcon };
    } else {
      const key = scKeySelect.value || "c";
      const modifiers = Array.from(modalMods);
      const fallback = formatCombo({ key, modifiers });
      const name = (scNameInput.value || "").trim() || fallback;
      item = { id: editingShortcutId || `sc-${Date.now()}`, name, kind: "shortcut", key, modifiers, icon: modalIcon };
    }
    if (editingShortcutId) {
      deckButtons = deckButtons.map((x) => (x.id === editingShortcutId ? item : x));
    } else {
      deckButtons.push(item);
    }
    saveDeck();
    renderShortcuts();
    closeShortcutModal();
  });

  deleteShortcutBtn.addEventListener("click", () => {
    if (editingShortcutId) {
      deckButtons = deckButtons.filter((x) => x.id !== editingShortcutId);
      saveDeck();
      renderShortcuts();
    }
    closeShortcutModal();
  });

  function moveEditingButton(offset) {
    if (!editingShortcutId) return;
    const idx = deckButtons.findIndex((x) => x.id === editingShortcutId);
    const target = idx + offset;
    if (idx < 0 || target < 0 || target >= deckButtons.length) return;
    const [item] = deckButtons.splice(idx, 1);
    deckButtons.splice(target, 0, item);
    saveDeck();
    renderShortcuts();
    closeShortcutModal();
  }

  if (moveLeftBtn) moveLeftBtn.addEventListener("click", () => moveEditingButton(-1));
  if (moveRightBtn) moveRightBtn.addEventListener("click", () => moveEditingButton(1));

  if (resetDeckBtn) {
    resetDeckBtn.addEventListener("click", () => {
      deckButtons = DEFAULT_DECK.map((x) => ({ ...x }));
      saveDeck();
      renderShortcuts();
      closeSettings();
    });
  }

  function setTab(nextTab) {
    activeTab = nextTab;
    localStorage.setItem(STORAGE_KEYS.tab, activeTab);
    body.setAttribute("data-tab", activeTab);
    tabTrackpadBtn.classList.toggle("active", activeTab === "trackpad");
    tabConsoleBtn.classList.toggle("active", activeTab === "console");
    padEl.classList.toggle("hidden", activeTab !== "trackpad");
    consoleViewEl.classList.toggle("hidden", activeTab !== "console");
    applyTopBarVisibility();
    if (activeTab === "console" && mode === "drag") {
      sendOrderedAction({ type: "dragEnd" });
      setMode("move");
    }
  }

  tabTrackpadBtn.addEventListener("click", () => setTab("trackpad"));
  tabConsoleBtn.addEventListener("click", () => setTab("console"));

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
  renderShortcuts();
  setTab(activeTab);
  setMode("move");
  connect();
})();
