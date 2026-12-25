/**
 * ============================================================================
 * Aureus Native macOS Theme Runtime for draw.io
 *
 * Manages theme activation, macOS layout era resolution (Golden Gate flat
 * vs. Tahoe floating sidebars), CSS scroll-timeline & canvas overlay
 * scrollbars, SVG accent tinting, native menu blink-on-click feedback, and
 * the Fusion/Aureus theme switcher.
 * ============================================================================
 */
(function () {
  // --------------------------------------------------------------------------
  // 1. Runtime State & Overlay Element References
  // --------------------------------------------------------------------------
  let detectedSystemEra = localStorage.getItem('.aureus-sys-era') || 'goldengate';
  let systemShowScrollBars = localStorage.getItem('.aureus-show-scrollbars') || 'automatic';
  let isFlashing = false;
  let replayTarget = null;
  let pendingSnapshot = null;

  const timersV = new WeakMap();
  const timersH = new WeakMap();
  const rafsV = new WeakMap();
  const rafsH = new WeakMap();
  const activeScrollers = new Set();
  let isMouseScrollMode = false;

  let overlayV = null;
  let overlayH = null;
  let thumbV = null;
  let thumbH = null;
  let draggingAxis = null;
  let dragStartPos = 0;
  let dragStartScroll = 0;

  const hideTimersV = new WeakMap();
  const hideTimersH = new WeakMap();
  const panelOverlays = [];
  let draggingPanel = null;
  let panelResizeObs = null;

  // --------------------------------------------------------------------------
  // 2. Theme & Layout Era Detection (Golden Gate Flat vs. Tahoe Floating)
  // --------------------------------------------------------------------------
  const isFusionActive = () => {
    const b = document.body;
    return !!(b && b.classList.contains('geSimpleModern') && !b.classList.contains('geClassic'));
  };

  const hideAllCustomOverlays = () => {
    if (overlayV && overlayV.style.display !== 'none') overlayV.style.display = 'none';
    if (overlayH && overlayH.style.display !== 'none') overlayH.style.display = 'none';
    panelOverlays.forEach((p) => {
      if (p.track.style.display !== 'none') p.track.style.display = 'none';
      if (p.cover.style.display !== 'none') p.cover.style.display = 'none';
    });
    teardownDialogOverlays();
  };

  // Optional override via draw.io's JSON Configuration ("aureusEra": "tahoe" | "goldengate")
  const getConfigEra = () => {
    try {
      const raw = localStorage.getItem('.drawio-config');
      if (raw) {
        const cfg = JSON.parse(raw);
        const val = typeof cfg?.aureusEra === 'string' ? cfg.aureusEra.trim().toLowerCase() : '';
        if (val === 'tahoe' || val === 'goldengate') return val;
      }
    } catch (_) {}
    return '';
  };

  // Priority: draw.io JSON config -> localStorage manual pin -> Electron OS/plist detection
  const getActiveEra = () => {
    const cfgEra = getConfigEra();
    if (cfgEra) return cfgEra;
    const override = localStorage.getItem('.aureus-era');
    if (override === 'tahoe' || override === 'goldengate') return override;
    return detectedSystemEra === 'tahoe' ? 'tahoe' : 'goldengate';
  };

  // Attach .geAureus synchronously inside fusion.min.js's body.classList.toggle("geSimpleModern", g)
  const origClassListAdd = DOMTokenList.prototype.add;
  DOMTokenList.prototype.add = function (...tokens) {
    if (
      document.body &&
      this === document.body.classList &&
      tokens.includes('geSimpleModern') &&
      !tokens.includes('geClassic') &&
      localStorage.getItem('.aureus-theme') !== '0'
    ) {
      const eraCls = getActiveEra() === 'tahoe' ? 'geAureusTahoe' : 'geAureusGoldenGate';
      return origClassListAdd.call(this, ...tokens, 'geAureus', eraCls);
    }
    return origClassListAdd.apply(this, tokens);
  };

  const origClassListToggle = DOMTokenList.prototype.toggle;
  DOMTokenList.prototype.toggle = function (token, force) {
    const res = arguments.length > 1
      ? origClassListToggle.call(this, token, force)
      : origClassListToggle.call(this, token);
    if (document.body && this === document.body.classList && token === 'geSimpleModern') {
      const enabled = res && !this.contains('geClassic') && localStorage.getItem('.aureus-theme') !== '0';
      origClassListToggle.call(this, 'geAureus', enabled);
      if (enabled) {
        const tahoe = getActiveEra() === 'tahoe';
        origClassListToggle.call(this, 'geAureusTahoe', tahoe);
        origClassListToggle.call(this, 'geAureusGoldenGate', !tahoe);
      } else {
        this.remove('geAureusTahoe', 'geAureusGoldenGate');
      }
    }
    return res;
  };

  // Syncs body classes (.geAureus, .geAureusTahoe, .geAureusGoldenGate) and refreshes ruler layout
  let isSyncingBodyClass = false;
  function isAureusActive() {
    const b = document.body;
    if (!b) return false;
    if (isSyncingBodyClass) return b.classList.contains('geAureus');
    isSyncingBodyClass = true;
    try {
      const prevAureus = b.classList.contains('geAureus');
      const prevTahoe = b.classList.contains('geAureusTahoe');
      const prevGG = b.classList.contains('geAureusGoldenGate');

      if (!isFusionActive()) {
        b.classList.remove('geAureus', 'geAureusGoldenGate', 'geAureusTahoe');
        hideAllCustomOverlays();
        if (typeof clearAureusRailState === 'function') {
          clearAureusRailState(window.__aureusEditorUi);
        }
        if (prevAureus) {
          requestAnimationFrame(() => window.__aureusEditorUi?.refresh?.());
        }
        return false;
      }

      const enabled = localStorage.getItem('.aureus-theme') !== '0';
      if (b.classList.contains('geAureus') !== enabled) {
        b.classList.toggle('geAureus', enabled);
      }

      if (!enabled) {
        b.classList.remove('geAureusGoldenGate', 'geAureusTahoe');
        hideAllCustomOverlays();
        if (typeof clearAureusRailState === 'function') {
          clearAureusRailState(window.__aureusEditorUi);
        }
        if (prevAureus) {
          requestAnimationFrame(() => window.__aureusEditorUi?.refresh?.());
        }
        return false;
      }

      const era = getActiveEra();
      b.classList.toggle('geAureusTahoe', era === 'tahoe');
      b.classList.toggle('geAureusGoldenGate', era !== 'tahoe');

      if (
        !prevAureus ||
        prevTahoe !== b.classList.contains('geAureusTahoe') ||
        prevGG !== b.classList.contains('geAureusGoldenGate')
      ) {
        requestAnimationFrame(() => {
          if (window.__aureusEditorUi && typeof window.__aureusEditorUi.refresh === 'function') {
            window.__aureusEditorUi.refresh();
          }
        });
      }
      return true;
    } finally {
      isSyncingBodyClass = false;
    }
  }

  // Invoked by Electron main process on window load with resolved OS + .plist era
  window.__setAureusSystemEra = (era) => {
    if (era === 'tahoe' || era === 'goldengate') {
      detectedSystemEra = era;
      localStorage.setItem('.aureus-sys-era', era);
      if (document.body) isAureusActive();
    }
  };

  // --------------------------------------------------------------------------
  // 3. Pointer / Wheel Input Mode Detection (Trackpad vs. Discrete Mouse Wheel)
  // --------------------------------------------------------------------------
  const updateInputMode = (e) => {
    if (window.matchMedia('(pointer: coarse)').matches) {
      isMouseScrollMode = false;
      document.documentElement.classList.remove('geSmMouseScroll');
      return;
    }
    const isDiscreteWheel =
      e.deltaMode !== 0 ||
      (e.deltaX === 0 && Math.abs(e.deltaY) >= 40 && Number.isInteger(e.deltaY) && e.deltaY % 40 === 0);
    isMouseScrollMode = isDiscreteWheel;
    document.documentElement.classList.toggle('geSmMouseScroll', isDiscreteWheel);
  };

  const syncShowScrollBarsClass = () => {
    const active = isAureusActive() && systemShowScrollBars === 'always';
    document.documentElement.classList.toggle('geAureusAlwaysScrollbars', active);
  };

  window.__setAureusShowScrollBars = (mode) => {
    if (mode === 'always' || mode === 'when-scrolling' || mode === 'automatic') {
      systemShowScrollBars = mode;
      localStorage.setItem('.aureus-show-scrollbars', mode);
      syncShowScrollBarsClass();
      if (document.body) syncCanvasOverlays();
    }
  };

  // --------------------------------------------------------------------------
  // 4. Canvas Overlay Scrollbar Setup
  // --------------------------------------------------------------------------
  const ensureCanvasOverlays = () => {
    if ((overlayV && overlayH) || !document.body) return;

    overlayV = document.createElement('div');
    overlayV.className = 'geSmCanvasSbTrack geSmCanvasSbV';
    overlayV.style.display = 'none';
    thumbV = document.createElement('div');
    thumbV.className = 'geSmCanvasSbThumb';
    overlayV.appendChild(thumbV);

    overlayH = document.createElement('div');
    overlayH.className = 'geSmCanvasSbTrack geSmCanvasSbH';
    overlayH.style.display = 'none';
    thumbH = document.createElement('div');
    thumbH.className = 'geSmCanvasSbThumb';
    overlayH.appendChild(thumbH);

    document.body.append(overlayV, overlayH);    // Bind hover-latch, thumb-drag, and track-jump interactions for canvas scrollbars
    const bindOverlayEvents = (track, thumb, axis) => {
      const latchTrack = () => {
        if (!isAureusActive()) return;
        const dc = document.querySelector('.geDiagramContainer');
        if (!dc) return;
        dc.classList.add(
          axis === 'V' ? 'geSmScrollingV' : 'geSmScrollingH',
          axis === 'V' ? 'geSmWellHoverV' : 'geSmWellHoverH'
        );
        track.classList.add('geSmSbVisible', 'geSmWellLatched');
        scheduleHideAxis(dc, axis);
      };

      track.addEventListener('pointerenter', latchTrack);
      track.addEventListener('pointermove', latchTrack);

      thumb.addEventListener('pointerdown', (e) => {
        if (!isAureusActive()) return;
        const dc = document.querySelector('.geDiagramContainer');
        if (!dc) return;
        e.preventDefault();
        e.stopPropagation();
        draggingAxis = axis;
        dragStartPos = axis === 'V' ? e.clientY : e.clientX;
        dragStartScroll = axis === 'V' ? dc.scrollTop : dc.scrollLeft;
        latchTrack();
      });

      track.addEventListener('pointerdown', (e) => {
        if (!isAureusActive() || e.target === thumb) return;
        const dc = document.querySelector('.geDiagramContainer');
        if (!dc) return;
        e.preventDefault();
        e.stopPropagation();
        latchTrack();
        const tr = track.getBoundingClientRect();
        if (axis === 'V') {
          const ratio = Math.max(0, Math.min(1, (e.clientY - tr.top) / tr.height));
          dc.scrollTop = ratio * (dc.scrollHeight - dc.clientHeight);
        } else {
          const ratio = Math.max(0, Math.min(1, (e.clientX - tr.left) / tr.width));
          dc.scrollLeft = ratio * (dc.scrollWidth - dc.clientWidth);
        }
      });
    };

    bindOverlayEvents(overlayV, thumbV, 'V');
    bindOverlayEvents(overlayH, thumbH, 'H');

    window.addEventListener('pointermove', (e) => {
      if (!draggingAxis || !isAureusActive()) return;
      const dc = document.querySelector('.geDiagramContainer');
      if (!dc) return;
      if (draggingAxis === 'V') {
        const tr = overlayV.getBoundingClientRect();
        const maxThumbTravel = Math.max(1, tr.height - thumbV.offsetHeight);
        const maxScroll = Math.max(0, dc.scrollHeight - dc.clientHeight);
        dc.scrollTop = dragStartScroll + ((e.clientY - dragStartPos) / maxThumbTravel) * maxScroll;
        scheduleHideAxis(dc, 'V');
      } else {
        const tr = overlayH.getBoundingClientRect();
        const maxThumbTravel = Math.max(1, tr.width - thumbH.offsetWidth);
        const maxScroll = Math.max(0, dc.scrollWidth - dc.clientWidth);
        dc.scrollLeft = dragStartScroll + ((e.clientX - dragStartPos) / maxThumbTravel) * maxScroll;
        scheduleHideAxis(dc, 'H');
      }
    }, true);

    window.addEventListener('pointerup', () => {
      if (!draggingAxis) return;
      const dc = document.querySelector('.geDiagramContainer');
      const finishedAxis = draggingAxis;
      draggingAxis = null;
      if (dc && isAureusActive()) scheduleHideAxis(dc, finishedAxis);
    }, true);
  };

  // --------------------------------------------------------------------------
  // 5. Scroll-Timeline Sidebar & Format Panel Overlay Setup
  // --------------------------------------------------------------------------
  const ensurePanelOverlays = () => {
    if (panelOverlays.length || !document.body) return;
    document.querySelectorAll('.geSmPanelSbLibsCover, .geSmPanelSbTrack.geSmPanelSbLibs').forEach((el) => el.remove());

    panelResizeObs = new ResizeObserver(() => {
      if (isAureusActive()) syncPanelOverlays();
    });

    const specs = [
      {
        key: 'left',
        sideCls: 'geSmPanelSbLeft',
        getScroller: () => {
          const libsOpen = document.querySelector('.geSidebarContainer.geSmLibsOpen .geSmLibs');
          if (libsOpen) return libsOpen;
          return document.querySelector('.geSidebarContainer:not(.geFormatContainer) > div:first-child');
        },
        getHost: () => document.querySelector('.geSidebarContainer:not(.geFormatContainer)')
      },
      {
        key: 'right',
        sideCls: 'geSmPanelSbRight',
        getScroller: () => document.querySelector('.geFormatContainer'),
        getHost: () => document.querySelector('.geFormatContainer')
      }
    ];

    specs.forEach((spec) => {
      const cover = document.createElement('div');
      cover.className = 'geSmPanelSbCover';
      const track = document.createElement('div');
      track.className = `geSmPanelSbTrack ${spec.sideCls}`;
      const thumb = document.createElement('div');
      thumb.className = 'geSmPanelSbThumb';
      track.appendChild(thumb);
      document.body.appendChild(cover);
      document.body.appendChild(track);

      const item = {
        ...spec,
        cover,
        track,
        thumb,
        hideTimer: null,
        hostBound: null,
        scObserved: null,
        childObserved: null,
        observedSet: null,
        activeScroller: null,
        scrollBound: null,
        scrollHandler: null,
        rafId: 0,
        isLibs: false,
        metrics: null
      };

      const syncThumbTransform = () => {
        item.rafId = 0;
        const sc = item.activeScroller;
        if (!sc || !item.metrics) return;
        const { maxScroll, maxThumbTravel } = item.metrics;
        if (!item.isLibs) {
          item.thumb.style.transform = '';
          return;
        }
        const ratio = Math.max(0, Math.min(1, sc.scrollTop / maxScroll));
        item.thumb.style.transform = `translateY(${(ratio * maxThumbTravel).toFixed(2)}px)`;
      };

      const scheduleThumbSync = () => {
        if (!item.rafId) {
          item.rafId = requestAnimationFrame(syncThumbTransform);
        }
      };

      item.scheduleThumbSync = scheduleThumbSync;

      const showTrack = () => {
        if (!isAureusActive()) return;
        clearTimeout(item.hideTimer);
        track.classList.add('geSmSbVisible');
        const delay = isMouseScrollMode ? 1800 : 1100;
        item.hideTimer = setTimeout(() => {
          const host = item.getHost();
          if (draggingPanel === item || track.matches(':hover') || host?.matches(':hover')) {
            showTrack();
            return;
          }
          track.classList.remove('geSmSbVisible');
        }, delay);
      };

      track.addEventListener('pointerenter', showTrack);
      track.addEventListener('pointermove', showTrack);

      thumb.addEventListener('pointerdown', (e) => {
        const sc = item.getScroller();
        if (!isAureusActive() || !sc) return;
        e.preventDefault();
        e.stopPropagation();
        draggingPanel = item;
        dragStartPos = e.clientY;
        dragStartScroll = sc.scrollTop;
        showTrack();
      });

      track.addEventListener('pointerdown', (e) => {
        const sc = item.getScroller();
        if (!isAureusActive() || !sc || e.target === thumb) return;
        e.preventDefault();
        e.stopPropagation();
        showTrack();
        const tr = track.getBoundingClientRect();
        const ratio = Math.max(0, Math.min(1, (e.clientY - tr.top) / Math.max(1, tr.height)));
        sc.scrollTop = ratio * (sc.scrollHeight - sc.clientHeight);
        scheduleThumbSync();
      });

      item.showTrack = showTrack;
      panelOverlays.push(item);
    });

    window.addEventListener('pointermove', (e) => {
      if (!draggingPanel || !isAureusActive()) return;
      const sc = draggingPanel.getScroller();
      if (!sc || !draggingPanel.metrics) return;
      const { maxThumbTravel, maxScroll } = draggingPanel.metrics;
      sc.scrollTop = dragStartScroll + ((e.clientY - dragStartPos) / Math.max(1, maxThumbTravel)) * maxScroll;
      draggingPanel.scheduleThumbSync?.();
      draggingPanel.showTrack();
    }, true);

    window.addEventListener('pointerup', () => {
      if (!draggingPanel) return;
      const finished = draggingPanel;
      draggingPanel = null;
      if (isAureusActive()) finished.showTrack();
    }, true);
  };

  // Sizes and positions the CSS scroll-timeline overlay scrollbars for the side panels
  const syncPanelOverlays = () => {
    if (!isAureusActive()) {
      panelOverlays.forEach((p) => {
        p.track.style.display = 'none';
        p.cover.style.display = 'none';
        p.track.classList.remove('geSmLibsOverlay');
        p.thumb.style.transform = '';
      });
      return;
    }
    ensurePanelOverlays();
    const modalOpen = !!document.querySelector('.geDialog');

    panelOverlays.forEach((item) => {
      const sc = item.getScroller();
      const host = item.getHost();
      if (!sc || !host || modalOpen) {
        item.track.style.display = 'none';
        item.cover.style.display = 'none';
        item.track.classList.remove('geSmLibsOverlay');
        item.thumb.style.transform = '';
        item.activeScroller = null;
        return;
      }

      const isLibs = item.key === 'left' && sc.classList.contains('geSmLibs');
      item.isLibs = isLibs;
      item.track.classList.toggle('geSmLibsOverlay', isLibs);

      if (item.scrollBound !== sc) {
        if (item.scrollBound && item.scrollHandler) {
          item.scrollBound.removeEventListener('scroll', item.scrollHandler);
        }
        item.scrollBound = sc;
        item.scrollHandler = () => {
          item.scheduleThumbSync?.();
          item.showTrack();
        };
        sc.addEventListener('scroll', item.scrollHandler, { passive: true });
      }

      if (item.hostBound !== host) {
        item.hostBound = host;
        host.addEventListener('pointerenter', () => { syncPanelOverlays(); item.showTrack(); }, { passive: true });
        host.addEventListener('pointermove', () => item.showTrack(), { passive: true });
      }
      if (item.scObserved !== sc) {
        item.scObserved = sc;
        item.observedSet = new WeakSet();
        panelResizeObs.observe(sc);
      }
      Array.from(sc.children).forEach((child) => {
        if (!item.observedSet) item.observedSet = new WeakSet();
        if (!item.observedSet.has(child)) {
          item.observedSet.add(child);
          panelResizeObs.observe(child);
        }
      });

      const r = sc.getBoundingClientRect();
      const scrollH = sc.scrollHeight;
      const clientH = sc.clientHeight;
      if (r.width <= 0 || r.height <= 0 || scrollH <= clientH + 1) {
        item.metrics = null;
        item.track.style.display = 'none';
        item.cover.style.display = 'none';
        item.thumb.style.transform = '';
        item.activeScroller = null;
        return;
      }

      const pad = 3;
      const trackH = Math.max(20, r.height - pad * 2);
      const thumbH = Math.max(28, (clientH / scrollH) * trackH);
      const maxScroll = Math.max(1, scrollH - clientH);
      const maxThumbTravel = Math.max(0, trackH - thumbH);

      item.cover.style.display = 'block';
      item.cover.style.left = `${r.right - 14}px`;
      item.cover.style.width = '14px';
      item.cover.style.top = `${r.top}px`;
      item.cover.style.height = `${r.height}px`;

      item.track.style.display = 'block';
      item.track.style.left = `${r.right - pad - 6}px`;
      item.track.style.top = `${r.top + pad}px`;
      item.track.style.height = `${trackH}px`;

      item.thumb.style.height = `${thumbH.toFixed(2)}px`;
      item.track.style.setProperty('--aureus-sb-travel', `${maxThumbTravel.toFixed(2)}px`);

      item.activeScroller = sc;
      item.metrics = { maxScroll, maxThumbTravel };
      item.scheduleThumbSync?.();
    });
  };

  // Auto-hide timer for the main diagram canvas scrollbars
  const scheduleHideAxis = (el, axis) => {
    const timers = axis === 'V' ? timersV : timersH;
    const hideTimers = axis === 'V' ? hideTimersV : hideTimersH;
    const rafs = axis === 'V' ? rafsV : rafsH;
    const scrollCls = axis === 'V' ? 'geSmScrollingV' : 'geSmScrollingH';
    const wellCls = axis === 'V' ? 'geSmWellHoverV' : 'geSmWellHoverH';

    clearTimeout(timers.get(el));
    clearTimeout(hideTimers.get(el));
    if (rafs.has(el)) {
      cancelAnimationFrame(rafs.get(el));
      rafs.delete(el);
    }

    const delay = isMouseScrollMode ? 1800 : 1400;
    timers.set(
      el,
      setTimeout(() => {
        const ov = axis === 'V' ? overlayV : overlayH;
        if (draggingAxis === axis || ov?.matches(':hover') || el.matches(`:has(.geSmCanvasSb${axis}:hover)`)) {
          scheduleHideAxis(el, axis);
          return;
        }
        el.classList.remove(scrollCls);
        if (el.classList.contains('geDiagramContainer') && ov) {
          const alwaysCanvasSb = document.documentElement.classList.contains('geAureusAlwaysScrollbars');
          if (!alwaysCanvasSb) ov.classList.remove('geSmSbVisible');
          hideTimers.set(
            el,
            setTimeout(() => {
              if (!alwaysCanvasSb && !ov.classList.contains('geSmSbVisible')) {
                el.classList.remove(wellCls);
                ov.classList.remove('geSmWellLatched');
              }
            }, 320)
          );
        } else {
          el.classList.remove(wellCls);
        }
        if (!el.classList.contains('geSmScrollingV') && !el.classList.contains('geSmScrollingH')) {
          activeScrollers.delete(el);
        }
      }, delay)
    );
  };

  // Sizes and positions the main diagram canvas vertical & horizontal overlay scrollbars
  const syncCanvasOverlays = () => {
    if (!isAureusActive()) {
      hideAllCustomOverlays();
      return;
    }
    ensureCanvasOverlays();
    syncPanelOverlays();
    const dc = document.querySelector('.geDiagramContainer');
    if (!dc || !overlayV || !overlayH) return;

    const r = dc.getBoundingClientRect();
    if (r.width <= 0 || r.height <= 0) {
      overlayV.style.display = 'none';
      overlayH.style.display = 'none';
      return;
    }

    const alwaysCanvasSb = document.documentElement.classList.contains('geAureusAlwaysScrollbars');
    const canV = dc.scrollHeight > dc.clientHeight + 1;
    const canH = dc.scrollWidth > dc.clientWidth + 1;
    const vEndPad = 2.5;
    const vRightPad = 3;
    const hEndPad = 3;
    const hBottomPad = 3.5;
    const sbThickness = 11;
    const hasDeadCorner = alwaysCanvasSb && canV && canH;

    if (canV) {
      const vBottomGap = hasDeadCorner ? (hBottomPad + sbThickness + vEndPad) : vEndPad;
      overlayV.style.display = 'block';
      overlayV.style.left = `${r.right - vRightPad - sbThickness}px`;
      overlayV.style.top = `${r.top + vEndPad}px`;
      overlayV.style.height = `${Math.max(20, r.height - vEndPad - vBottomGap)}px`;
      const trackH = overlayV.clientHeight;
      const thumbHVal = Math.max(24, Math.round((dc.clientHeight / dc.scrollHeight) * trackH));
      const maxScrollV = Math.max(1, dc.scrollHeight - dc.clientHeight);
      const topV = Math.round((dc.scrollTop / maxScrollV) * (trackH - thumbHVal));
      thumbV.style.height = `${thumbHVal}px`;
      thumbV.style.transform = `translateY(${topV}px)`;
      overlayV.classList.toggle('geSmSbVisible', alwaysCanvasSb || dc.classList.contains('geSmScrollingV'));
      overlayV.classList.toggle('geSmWellLatched', alwaysCanvasSb || dc.classList.contains('geSmWellHoverV'));
    } else {
      overlayV.style.display = 'none';
    }

    if (canH) {
      const hRightGap = hasDeadCorner ? (vRightPad + sbThickness + hEndPad) : hEndPad;
      overlayH.style.display = 'block';
      overlayH.style.left = `${r.left + hEndPad}px`;
      overlayH.style.top = `${r.bottom - hBottomPad - sbThickness}px`;
      overlayH.style.width = `${Math.max(20, r.width - hEndPad - hRightGap)}px`;
      const trackW = overlayH.clientWidth;
      const thumbWVal = Math.max(24, Math.round((dc.clientWidth / dc.scrollWidth) * trackW));
      const maxScrollH = Math.max(1, dc.scrollWidth - dc.clientWidth);
      const leftH = Math.round((dc.scrollLeft / maxScrollH) * (trackW - thumbWVal));
      thumbH.style.width = `${thumbWVal}px`;
      thumbH.style.transform = `translateX(${leftH}px)`;
      overlayH.classList.toggle('geSmSbVisible', alwaysCanvasSb || dc.classList.contains('geSmScrollingH'));
      overlayH.classList.toggle('geSmWellLatched', alwaysCanvasSb || dc.classList.contains('geSmWellHoverH'));
    } else {
      overlayH.style.display = 'none';
    }
  };

  // --------------------------------------------------------------------------
  // 6. Global Wheel, Scroll, Focus, & Resize Listeners
  // --------------------------------------------------------------------------
  window.addEventListener('wheel', (e) => {
    if (!isAureusActive()) return;
    updateInputMode(e);
    const dc = e.target.closest?.('.geDiagramContainer');
    if (dc) {
      if (Math.abs(e.deltaY) > 0) {
        dc.classList.add('geSmScrollingV');
        scheduleHideAxis(dc, 'V');
      }
      if (Math.abs(e.deltaX) > 0) {
        dc.classList.add('geSmScrollingH');
        scheduleHideAxis(dc, 'H');
      }
      syncCanvasOverlays();
      return;
    }
    const panel = panelOverlays.find((p) => p.getHost()?.contains(e.target));
    if (panel) panel.showTrack();
  }, { capture: true, passive: true });

  document.addEventListener('scroll', (e) => {
    if (!isAureusActive()) return;
    const t = e.target;
    if (t && t.nodeType === 1) {
      if (t.classList.contains('geDiagramContainer')) {
        syncCanvasOverlays();
      } else {
        const panel = panelOverlays.find((p) => p.getScroller() === t);
        if (panel) {
          panel.showTrack();
        } else if (t.scrollHeight > t.clientHeight || t.scrollWidth > t.clientWidth) {
          activeScrollers.add(t);
          t.classList.add('geSmScrollingV', 'geSmScrollingH');
          scheduleHideAxis(t, 'V');
          scheduleHideAxis(t, 'H');
        }
      }
    }
  }, true);

  window.addEventListener('focus', () => {
    if (!isAureusActive()) return;
    const dc = document.querySelector('.geDiagramContainer');
    if (dc) {
      if (dc.classList.contains('geSmScrollingV')) scheduleHideAxis(dc, 'V');
      if (dc.classList.contains('geSmScrollingH')) scheduleHideAxis(dc, 'H');
    }
  }, { passive: true });

  window.addEventListener('resize', () => {
    if (isAureusActive()) syncCanvasOverlays();
  }, { passive: true });

  // --------------------------------------------------------------------------
  // 7. Canvas SVG Data-URL Tinting & System Accent Variable Synchronization
  // --------------------------------------------------------------------------
  const svgTintCache = new Map();
  const origSvgUrls = new WeakMap();
  let isApplyingTint = false;
  let svgHookInstalled = false;
  const getCurrentAccentHex = () => (document.hasFocus() ? (applySystemAccentCssVars() || '#ef8f23') : '#8e8e93');

  // Rewrites draw.io's hardcoded selection blues (#1f5fdb / #6a9bff) to the active macOS accent
  const recolorSvgDataUrl = (url, accent) => {
    if (!url || typeof url !== 'string' || !url.startsWith('data:image/svg+xml')) return url;
    const focused = document.hasFocus();
    const key = `${focused ? '1' : '0'}|${accent}|${url}`;
    const hit = svgTintCache.get(key);
    if (hit) return hit;
    try {
      const tint = (raw) => {
        let s = raw.replace(/#(1f5fdb|6a9bff)/gi, accent);
        if (!focused) s = s.replace(/#fca000/gi, '#8e8e93');
        return s;
      };
      let out = url;
      if (url.startsWith('data:image/svg+xml;base64,')) {
        const raw = atob(url.slice('data:image/svg+xml;base64,'.length));
        const nextRaw = tint(raw);
        if (nextRaw !== raw) out = 'data:image/svg+xml;base64,' + btoa(nextRaw);
      } else {
        const raw = decodeURIComponent(url.slice(url.indexOf(',') + 1));
        const nextRaw = tint(raw);
        if (nextRaw !== raw) out = 'data:image/svg+xml,' + encodeURIComponent(nextRaw);
      }
      svgTintCache.set(key, out);
      return out;
    } catch (_) {
      return url;
    }
  };

  // Deferred hook installed after editor boot to avoid blocking initial stencil loads
  const installSvgTintHook = () => {
    if (svgHookInstalled || !window.SVGImageElement?.prototype) return;
    svgHookInstalled = true;

    const origSetAttr = SVGImageElement.prototype.setAttribute;
    SVGImageElement.prototype.setAttribute = function (name, val) {
      if (!isApplyingTint && (name === 'href' || name === 'xlink:href') && typeof val === 'string' && val.startsWith('data:image/svg+xml')) {
        origSvgUrls.set(this, val);
        if (isAureusActive()) val = recolorSvgDataUrl(val, getCurrentAccentHex());
      }
      return origSetAttr.call(this, name, val);
    };

    const origSetAttrNS = SVGImageElement.prototype.setAttributeNS;
    SVGImageElement.prototype.setAttributeNS = function (ns, name, val) {
      if (!isApplyingTint && (name === 'href' || name === 'xlink:href') && typeof val === 'string' && val.startsWith('data:image/svg+xml')) {
        origSvgUrls.set(this, val);
        if (isAureusActive()) val = recolorSvgDataUrl(val, getCurrentAccentHex());
      }
      return origSetAttrNS.call(this, ns, name, val);
    };
  };

  const XLINK_NS = 'http://www.' + 'w3.org/1999/xlink';
  const recolorCanvasSvgImages = (accent) => {
    isApplyingTint = true;
    try {
      document.querySelectorAll('.geDiagramContainer svg image').forEach((img) => {
        const cur = img.getAttribute('href') || img.getAttributeNS(XLINK_NS, 'href') || '';
        if (!origSvgUrls.has(img) && cur.startsWith('data:image/svg+xml')) origSvgUrls.set(img, cur);
        const base = origSvgUrls.get(img) || cur;
        const next = recolorSvgDataUrl(base, accent);
        if (next && next !== cur) {
          img.setAttribute('href', next);
          img.setAttributeNS(XLINK_NS, 'href', next);
        }
      });
    } finally {
      isApplyingTint = false;
    }
  };

  // Updates CSS custom properties (--sm-system-accent & --sm-system-on-accent) with WCAG contrast check
  const applySystemAccentCssVars = (rawHex) => {
    const root = document.documentElement;
    if (!root) return '';
    if (typeof rawHex === 'string') {
      const clean = rawHex.replace(/^#/, '').trim();
      if (clean.length >= 6) {
        const r = parseInt(clean.slice(0, 2), 16);
        const g = parseInt(clean.slice(2, 4), 16);
        const b = parseInt(clean.slice(4, 6), 16);
        if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) {
          const hex = `#${clean.slice(0, 6)}`;
          localStorage.setItem('.aureus-sys-accent', hex);
          const luma = (0.299 * r + 0.587 * g + 0.114 * b) / 255;
          root.style.setProperty('--sm-system-accent', hex);
          root.style.setProperty('--sm-system-on-accent', luma > 0.68 ? '#1d1d1f' : '#ffffff');
          return hex;
        }
      }
      localStorage.removeItem('.aureus-sys-accent');
      root.style.removeProperty('--sm-system-accent');
      root.style.removeProperty('--sm-system-on-accent');
      return '';
    }
    const cached = localStorage.getItem('.aureus-sys-accent') || '';
    return cached ? applySystemAccentCssVars(cached) : '';
  };

  // Invoked live by Electron main process whenever System Settings accent color changes
  window.__setAureusSystemAccent = (hex) => {
    applySystemAccentCssVars(hex);
    if (isAureusActive()) applyMacosSelectionColors();
  };

  applySystemAccentCssVars();

  // Syncs mxGraph selection handles, rubberband, and guide colors (desaturating to gray when unfocused)
  const applyMacosSelectionColors = () => {
    if (!window.mxConstants || !isAureusActive()) return;
    const focused = document.hasFocus();
    const sysHex = applySystemAccentCssVars();
    const accent = focused ? (sysHex || '#ef8f23') : '#8e8e93';
    const soft = focused ? (sysHex || '#ffd699') : '#b5b5ba';
    const handle = focused ? (sysHex || '#ffb340') : '#a1a1a6';

    mxConstants.VERTEX_SELECTION_COLOR = accent;
    mxConstants.EDGE_SELECTION_COLOR = accent;
    mxConstants.HANDLE_FILLCOLOR = accent;
    mxConstants.HANDLE_STROKECOLOR = '#ffffff';
    mxConstants.CONNECT_HANDLE_FILLCOLOR = soft;
    mxConstants.LABEL_HANDLE_FILLCOLOR = soft;
    mxConstants.OUTLINE_COLOR = accent;
    mxConstants.OUTLINE_HANDLE_FILLCOLOR = handle;
    mxConstants.OUTLINE_HANDLE_STROKECOLOR = accent;
    mxConstants.DEFAULT_VALID_COLOR = accent;
    mxConstants.GUIDE_COLOR = accent;
    mxConstants.CONNECT_TARGET_COLOR = accent;

    recolorCanvasSvgImages(accent);
  };

  // Ensures Fusion's right-hand icon rail stays visible when Aureus is enabled
  let ensuringRail = false;
  const ensureRailVisible = () => {
    if (ensuringRail || localStorage.getItem('.aureus-theme') === '0') return;
    ensuringRail = true;
    try {
      const raw = localStorage.getItem('.drawio-config');
      if (raw) {
        const cfg = JSON.parse(raw);
        if (cfg && cfg.simpleRail === false) {
          cfg.simpleRail = true;
          localStorage.setItem('.drawio-config', JSON.stringify(cfg));
        }
      }
      const ui = window.__aureusEditorUi;
      if (ui && typeof ui.isToolRailEnabled === 'function' && typeof ui.setToolRailEnabled === 'function') {
        if (!ui.isToolRailEnabled()) ui.setToolRailEnabled(true);
      }
    } catch (_) {}
    finally {
      ensuringRail = false;
    }
  };

  // --------------------------------------------------------------------------
  // 8. Native macOS Menu Item Click Flash & Rail Context-Menu Suppression
  // --------------------------------------------------------------------------
  ['contextmenu', 'mousedown', 'pointerdown'].forEach((evt) => {
    document.addEventListener(evt, (e) => {
      if (!isAureusActive() || (evt !== 'contextmenu' && e.button !== 2)) return;
      if (e.target?.closest?.('.geSmRailBar')) {
        e.stopImmediatePropagation();
        e.preventDefault();
      }
    }, true);
  });

  const swallow = (e) => {
    if (!isFlashing || e.target === replayTarget) return;
    e.stopImmediatePropagation();
    e.preventDefault();
  };

  // Replicates macOS NSMenu blink-on-click feedback before executing menu actions
  ['pointerdown', 'mousedown', 'pointerup', 'mouseup', 'click'].forEach((evt) => {
    document.addEventListener(evt, (e) => {
      if (!isAureusActive()) return;
      if (isFlashing) { swallow(e); return; }
      if (evt !== 'pointerup' && evt !== 'mouseup') return;

      const row = e.target.closest('div.mxPopupMenu.geSmMenu tr.mxPopupMenuItem, div.mxPopupMenu.geSmMenu tr.mxPopupMenuItemHover');
      const menu = row?.closest('div.mxPopupMenu.geSmMenu');
      if (!menu || !row || row.hasAttribute('aria-haspopup') || menu.classList.contains('geAureusThemeDropdown')) return;

      e.stopImmediatePropagation();
      e.preventDefault();
      isFlashing = true;

      const openMenus = [...document.querySelectorAll('div.mxPopupMenu.geSmMenu:not(.geSmExit)')];
      const targetMenuIdx = openMenus.indexOf(menu);
      const targetRowIdx = [...menu.querySelectorAll('tr')].indexOf(row);

      row.classList.remove('mxPopupMenuItemHover');
      row.classList.add('mxPopupMenuItem');

      setTimeout(() => {
        row.classList.remove('mxPopupMenuItem');
        row.classList.add('mxPopupMenuItemHover');

        setTimeout(() => {
          const clones = openMenus.map((m, idx) => {
            const c = m.cloneNode(true);
            c.classList.add('geSmExit');
            c.style.animation = 'none';
            c.style.opacity = '1';
            if (idx !== targetMenuIdx) c.classList.add('geSmSubduedExit');
            else {
              const r = c.querySelectorAll('tr')[targetRowIdx];
              if (r) {
                r.classList.remove('mxPopupMenuItem');
                r.classList.add('mxPopupMenuItemHover');
              }
            }
            return c;
          });
          pendingSnapshot = { time: performance.now(), clones };

          replayTarget = e.target;
          const opts = { bubbles: true, cancelable: true, view: window, clientX: e.clientX, clientY: e.clientY, button: e.button };
          e.target.dispatchEvent(new PointerEvent('pointerup', opts));
          e.target.dispatchEvent(new MouseEvent('mouseup', opts));
          e.target.dispatchEvent(new MouseEvent('click', opts));
          replayTarget = null;
          isFlashing = false;
        }, 55);
      }, 55);
    }, true);
  });
  // --------------------------------------------------------------------------
  // 9. Custom Theme Switcher Pill & Dropdown Popover
  // --------------------------------------------------------------------------
  const openAureusThemeDropdown = (anchorEl) => {
    document.querySelectorAll('.geAureusThemeDropdown').forEach((el) => el.remove());

    const pop = document.createElement('div');
    pop.className = 'mxPopupMenu geSmMenu geAureusThemeDropdown';
    const rect = anchorEl.getBoundingClientRect();
    pop.style.cssText = `position: fixed; z-index: 10050; top: ${rect.bottom + 4}px; right: ${Math.max(8, window.innerWidth - rect.right)}px; min-width: 170px;`;

    const tbl = document.createElement('table');
    tbl.className = 'mxPopupMenu';
    const tbody = document.createElement('tbody');
    const getRes = (k, fb) => (window.mxResources?.get(k) || fb);
    const aureusOn = isAureusActive();

    const checkSvg = `<svg width="11" height="11" viewBox="0 0 12 12" fill="none" style="position:absolute;left:11px;top:50%;transform:translateY(-50%);pointer-events:none;"><path d="M2.2 6.4L4.8 9L9.8 3.2" stroke="currentColor" stroke-width="1.75" stroke-linecap="round" stroke-linejoin="round"/></svg>`;

    const closePop = (ev) => {
      if (!pop.contains(ev.target) && !anchorEl.contains(ev.target)) {
        pop.remove();
        document.removeEventListener('pointerdown', closePop, true);
      }
    };

    // Safely dismisses both the theme popover and draw.io's underlying menu handler
    const dismissAllMenus = () => {
      pop.remove();
      document.removeEventListener('pointerdown', closePop, true);
      const ui = window.__aureusEditorUi;
      if (ui && typeof ui.hideCurrentMenu === 'function') {
        ui.hideCurrentMenu();
      } else {
        document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', code: 'Escape', keyCode: 27, which: 27, bubbles: true }));
      }
    };

    const resetThemePillState = () => {
      document.querySelectorAll('.geAureusThemePill').forEach((el) => {
        delete el.dataset.aureusState;
      });
    };

    const items = [
      { id: 'aureus', label: 'Aureus', checked: aureusOn },
      { id: 'fusion', label: 'Fusion', checked: !aureusOn },
      { sep: true },
      { id: 'simple', label: getRes('simple', 'Simple'), checked: false },
      { id: 'kennedy', label: getRes('classic', 'Classic'), checked: false },
      { id: 'atlas', label: getRes('atlas', 'Atlas'), checked: false },
      { id: 'min', label: getRes('minimal', 'Minimal'), checked: false },
      { id: 'sketch', label: 'Sketch', checked: false }
    ];

    items.forEach((t) => {
      if (t.sep) {
        const tr = document.createElement('tr');
        tr.innerHTML = '<td colspan="3"><hr></td>';
        tbody.appendChild(tr);
        return;
      }

      const tr = document.createElement('tr');
      tr.className = 'mxPopupMenuItem';
      if (t.checked) tr.setAttribute('aria-checked', 'true');

      const tdIcon = document.createElement('td');
      tdIcon.className = 'mxPopupMenuIcon';
      tdIcon.style.position = 'relative';
      if (t.checked && !aureusOn) tdIcon.innerHTML = checkSvg;

      const tdLabel = document.createElement('td');
      tdLabel.textContent = t.label;
      if (!aureusOn) tdLabel.style.paddingLeft = '28px';

      const tdRight = document.createElement('td');
      tr.append(tdIcon, tdLabel, tdRight);

      tr.addEventListener('pointerenter', () => { tr.className = 'mxPopupMenuItemHover'; });
      tr.addEventListener('pointerleave', () => { tr.className = 'mxPopupMenuItem'; });

      tr.addEventListener('pointerdown', (e) => {
        e.stopImmediatePropagation();
        e.preventDefault();
        dismissAllMenus();
        const ui = window.__aureusEditorUi;
        if (t.id === 'aureus') {
          localStorage.setItem('.aureus-theme', '1');
          resetThemePillState();
          ensureRailVisible();
          isAureusActive();
          applyMacosSelectionColors();
          syncCanvasOverlays();
          syncAboutDialogThemeLabel();
        } else if (t.id === 'fusion') {
          localStorage.setItem('.aureus-theme', '0');
          resetThemePillState();
          isAureusActive();
          syncAboutDialogThemeLabel();
        } else if (t.id === 'kennedy') {
          if (ui && typeof ui.switchFromFusion === 'function') {
            ui.switchFromFusion();
          } else if (ui && typeof ui.setCurrentTheme === 'function') {
            ui.setCurrentTheme('kennedy');
          }
        } else if (ui && typeof ui.setCurrentTheme === 'function') {
          ui.setCurrentTheme(t.id);
          if (t.id !== 'simple' && typeof ui.alert === 'function' && !document.querySelector('.geDialog')) {
            ui.alert(getRes('restartForChangeRequired', 'Please restart the application for the theme change to take effect.'));
          }
        }
      }, true);

      tbody.appendChild(tr);
    });

    tbl.appendChild(tbody);
    pop.appendChild(tbl);
    document.body.appendChild(pop);

    setTimeout(() => document.addEventListener('pointerdown', closePop, true), 0);
  };

  const applyThemePillState = (badge, aureusOn) => {
    const state = aureusOn ? '1' : '0';
    if (badge.dataset.aureusState === state) return;
    badge.dataset.aureusState = state;
    if (aureusOn) {
      badge.style.background = '';
      badge.style.borderColor = '';
      badge.style.color = '';
      badge.innerHTML = '<span>Aureus</span><span style="font-family:\'SF Pro Text\',\'.SF NS Symbols\',-apple-system,sans-serif;font-size:0.85em;font-weight:600;line-height:1;">\u{100188}</span>';
    } else {
      badge.style.background = 'var(--sm-accent)';
      badge.style.borderColor = 'var(--sm-accent)';
      badge.style.color = 'var(--sm-on-accent, #ffffff)';
      badge.innerHTML = '<span>Fusion</span><svg width="8" height="8" viewBox="0 0 12 12" fill="none" style="align-self:center;flex-shrink:0;"><path d="M2.5 4.5L6 8L9.5 4.5" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/></svg>';
    }
  };

  // Replaces Fusion's static "FUSION" header badge with an interactive "Theme [Aureus/Fusion]" selector pill
  const decorateFusionThemeHead = () => {
    if (!isFusionActive()) return;
    const menu = document.querySelector('div.mxPopupMenu.geSmMenu:not(.geSmExit):not(.geAureusThemeDropdown)');
    if (!menu) return;

    const badge = menu.querySelector('.geSmMenuHead .geSmBadge');
    if (!badge || !badge.parentNode) return;

    const aureusOn = isAureusActive();
    const rawTheme = window.mxResources?.get('theme') || 'Theme';
    const titleTheme = rawTheme.charAt(0).toUpperCase() + rawTheme.slice(1).toLowerCase();

    if (!badge.dataset.aureusDecorated) {
      badge.dataset.aureusDecorated = '1';

      const group = document.createElement('span');
      group.className = 'geAureusThemeGroup';
      group.style.cssText = 'float: right; display: inline-flex; align-items: baseline; gap: 5px; pointer-events: auto;';

      const lbl = document.createElement('span');
      lbl.className = 'geAureusThemeLabel';
      lbl.textContent = titleTheme;
      lbl.style.cssText = 'font: inherit; color: inherit; text-transform: none; letter-spacing: normal;';

      badge.parentNode.insertBefore(group, badge);
      group.append(lbl, badge);

      badge.classList.add('geAureusThemePill');
      badge.style.float = 'none';
      badge.style.position = 'static';
      badge.style.display = 'inline-flex';
      badge.style.alignItems = 'baseline';
      badge.style.gap = '4px';
      badge.style.textTransform = 'none';
      badge.style.letterSpacing = 'normal';
      badge.style.cursor = 'default';
      badge.style.pointerEvents = 'auto';

      badge.addEventListener('pointerenter', () => {
        if (badge.dataset.aureusState === '0') badge.style.background = 'var(--sm-accent-hover, var(--sm-accent))';
      });
      badge.addEventListener('pointerleave', () => {
        if (badge.dataset.aureusState === '0') badge.style.background = 'var(--sm-accent)';
      });

      badge.addEventListener('pointerdown', (e) => {
        e.stopImmediatePropagation();
        e.preventDefault();
        openAureusThemeDropdown(badge);
      }, true);

      // Hide Fusion's redundant "Switch to Classic" footer item now handled by the pill menu
      const rows = [...menu.querySelectorAll('table.mxPopupMenu > tbody > tr')];
      const lastRow = rows.at(-1);
      if (lastRow && !lastRow.hasAttribute('data-sm-toggle') && !lastRow.hasAttribute('aria-haspopup')) {
        lastRow.style.display = 'none';
        const prevRow = rows.at(-2);
        if (prevRow && prevRow.querySelector('hr')) prevRow.style.display = 'none';
      }
    } else {
      const lbl = menu.querySelector('.geSmMenuHead .geAureusThemeLabel');
      if (lbl && lbl.textContent !== titleTheme) lbl.textContent = titleTheme;
    }

    applyThemePillState(badge, aureusOn);
  };

  // --------------------------------------------------------------------------
  // 10. First-Install Welcome Toast (Shown Once When Opening in Stock Fusion)
  // --------------------------------------------------------------------------
  const AUREUS_INSTALL_ID = '__AUREUS_INSTALL_ID__';

  // Surgical rewrite scoped strictly to the About dialog's theme pill (.geSmAboutTheme > .geSmBadge)
  const syncAboutDialogThemeLabel = () => {
    const aureusOn = isAureusActive();
    document.querySelectorAll('.geDialog .geSmAbout .geSmAboutTheme > .geSmBadge').forEach((badge) => {
      if (badge.children.length > 0) return;
      const txt = (badge.textContent || '').trim();
      if (aureusOn && txt === 'Fusion') {
        if (!badge.dataset.aureusOrigText) badge.dataset.aureusOrigText = txt;
        badge.textContent = 'Aureus';
      } else if (!aureusOn && badge.dataset.aureusOrigText === 'Fusion' && txt === 'Aureus') {
        badge.textContent = badge.dataset.aureusOrigText;
        delete badge.dataset.aureusOrigText;
      }
    });
  };

  const maybeShowAureusWelcomeToast = () => {
    if (localStorage.getItem('.aureus-welcome-shown') === AUREUS_INSTALL_ID) return;

    setTimeout(() => {
      if (isAureusActive()) {
        localStorage.setItem('.aureus-welcome-shown', AUREUS_INSTALL_ID);
        return;
      }
      const existingToast = [...document.querySelectorAll('.geSmToast')].find(
        (el) => el.offsetParent !== null && el.textContent.trim().length > 0 && getComputedStyle(el).opacity !== '0'
      );
      if (existingToast) return;
      localStorage.setItem('.aureus-welcome-shown', AUREUS_INSTALL_ID);

      const toast = document.createElement('div');
      toast.className = 'geAureusWelcomeToast';
      toast.style.cssText = 'position: fixed !important; bottom: 20px !important; left: 50% !important; transform: translateX(-50%) !important; z-index: 10040 !important; display: inline-flex !important; align-items: center !important; gap: 10px !important; padding: 7px 12px 7px 14px !important; border-radius: 9999px !important; opacity: 1 !important; pointer-events: auto !important; background: light-dark(rgba(246, 246, 246, 0.92), rgba(36, 36, 38, 0.92)) !important; color: light-dark(#1d1d1f, #ececec) !important; border: 1px solid light-dark(rgba(0, 0, 0, 0.14), rgba(255, 255, 255, 0.16)) !important; box-shadow: 0 10px 28px rgba(0, 0, 0, 0.22) !important; backdrop-filter: blur(20px) !important; font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", sans-serif !important; font-size: 13px !important; white-space: nowrap !important;';

      const sparkle = document.createElement('span');
      sparkle.style.cssText = 'display: inline-flex !important; align-items: center !important; justify-content: center !important; width: 16px !important; height: 16px !important; flex-shrink: 0 !important; opacity: 0.85 !important;';
      sparkle.innerHTML = '<svg width="16" height="16" viewBox="0 0 16 16" fill="none"><path d="M6.5 2L7.6 5.4L11 6.5L7.6 7.6L6.5 11L5.4 7.6L2 6.5L5.4 5.4L6.5 2Z" stroke="currentColor" stroke-width="1.35" stroke-linejoin="round"/><path d="M12 9.5L12.6 11.4L14.5 12L12.6 12.6L12 14.5L11.4 12.6L9.5 12L11.4 11.4L12 9.5Z" stroke="currentColor" stroke-width="1.25" stroke-linejoin="round"/></svg>';

      const msg = document.createElement('span');
      msg.textContent = 'Do you wish to try Aureus, the new interface theme you have just installed?';

      const actionBtn = document.createElement('button');
      actionBtn.type = 'button';
      actionBtn.textContent = 'Switch to Aureus';
      actionBtn.style.cssText = 'background: none !important; border: none !important; padding: 0 2px !important; font: inherit !important; font-weight: 600 !important; color: #ff9500 !important; cursor: pointer !important;';
      actionBtn.addEventListener('click', () => {
        localStorage.setItem('.aureus-theme', '1');
        toast.remove();
        isAureusActive();
        applyMacosSelectionColors();
        syncCanvasOverlays();
      });

      const closeBtn = document.createElement('button');
      closeBtn.type = 'button';
      closeBtn.setAttribute('aria-label', 'Close');
      closeBtn.textContent = '×';
      closeBtn.style.cssText = 'background: none !important; border: none !important; padding: 0 4px !important; font-size: 16px !important; line-height: 1 !important; color: inherit !important; opacity: 0.6 !important; cursor: pointer !important;';
      closeBtn.addEventListener('click', () => {
        toast.remove();
      });

      toast.append(sparkle, msg, actionBtn, closeBtn);
      document.body.appendChild(toast);
    }, 1100);
  };

  // --------------------------------------------------------------------------
  // 11. Runtime EditorUi Capture & Microtask-Safe DOM Mutation Observer
  // --------------------------------------------------------------------------
  let appMenuUpdateRaf = null;

  const scheduleAppMenuUpdateFallback = () => {
    if (typeof window.__aureusScheduleAppMenuUpdate === 'function') {
      window.__aureusScheduleAppMenuUpdate();
      return;
    }
    if (appMenuUpdateRaf != null) return;
    appMenuUpdateRaf = requestAnimationFrame(() => {
      appMenuUpdateRaf = null;
      const ui = window.__aureusEditorUi;
      if (!ui) return;
      if (typeof ui.updateAppMenu === 'function') {
        ui.updateAppMenu();
      } else if (ui.menus && typeof ui.menus.updateAppMenu === 'function') {
        ui.menus.updateAppMenu();
      }
    });
  };

  const hookEditorUi = () => {
    if (window.EditorUi?.prototype && !EditorUi.prototype.__aureusHooked) {
      EditorUi.prototype.__aureusHooked = true;
      ['init', 'setCurrentTheme', 'switchFromFusion', 'updateActionStates', 'updateAppMenu'].forEach((fn) => {
        if (typeof EditorUi.prototype[fn] === 'function') {
          const orig = EditorUi.prototype[fn];
          EditorUi.prototype[fn] = function (...args) {
            if (!window.__aureusEditorUi) window.__aureusEditorUi = this;
            const res = orig.apply(this, args);
            if (fn === 'updateActionStates' || fn === 'setCurrentTheme') {
              scheduleAppMenuUpdateFallback();
            }
            return res;
          };
        }
      });
    }
  };

  window.__aureusTogglePages = () => {
    const ui = window.__aureusEditorUi;
    if (!ui) return false;

    if (typeof ui.isSimplePagesHostAvailable === 'function' && ui.isSimplePagesHostAvailable()) {
      ui.toggleSimplePagesHost?.();
    } else {
      ui.togglePageOverview?.(ui.smPagesBtn || null);
    }

    requestAnimationFrame(() => {
      if (typeof syncCanvasOverlays === 'function') syncCanvasOverlays();
      scheduleAppMenuUpdateFallback();
    });
    return true;
  };

  window.__aureusGetPagesMenuState = (uiArg) => {
    const ui = uiArg || window.__aureusEditorUi;
    if (!ui) return { available: false, checked: false, label: 'Pages' };

    const available =
      (typeof ui.isSimplePagesHostAvailable === 'function' && ui.isSimplePagesHostAvailable()) ||
      typeof ui.togglePageOverview === 'function';
    const label = (typeof mxResources !== 'undefined' && mxResources.get)
      ? (mxResources.get('pages') || 'Pages')
      : 'Pages';
    const dockedPages = document.querySelector('.geSmPageOverview.geSmPageOverviewDocked');
    const dockedPagesVisible = !!(dockedPages && dockedPages.offsetParent !== null);
    const formatPanelVisible = (typeof ui.isFormatPanelVisible === 'function')
      ? !!ui.isFormatPanelVisible()
      : true;
    const checked = dockedPagesVisible || (ui.currentPanelHost === 'pages' && formatPanelVisible);

    return { available, checked, label };
  };

  window.__aureusBuildPagesViewMenuItem = (popupMenu, parent, uiArg) => {
    const ui = uiArg || window.__aureusEditorUi;
    if (!ui || !popupMenu || typeof popupMenu.addItem !== 'function') return null;

    const state = window.__aureusGetPagesMenuState(ui);
    if (!state.available) return null;

    const invokePagesToggle = () => {
      if (typeof window.__aureusTogglePages === 'function') {
        window.__aureusTogglePages();
      } else if (typeof ui.isSimplePagesHostAvailable === 'function' && ui.isSimplePagesHostAvailable()) {
        ui.toggleSimplePagesHost?.();
      } else {
        ui.togglePageOverview?.(ui.smPagesBtn || null);
      }
      scheduleAppMenuUpdateFallback();
    };

    const pagesRow = popupMenu.addItem(state.label, null, invokePagesToggle, parent);
    if (pagesRow != null) {
      if (typeof pagesRow.activate !== 'function') {
        pagesRow.activate = invokePagesToggle;
      }
      pagesRow.appMenuKey = 'aureusPagesPanel';
      pagesRow.appMenuToggle = true;
      pagesRow.setAttribute('aria-checked', String(state.checked));
    }
    return pagesRow;
  };

  let menuRafPending = false;
  const handleMenus = (mutations) => {
    if (!document.querySelector('.geDiagramContainer')) return;

    const relevant = mutations.some((m) =>
      [...m.addedNodes, ...m.removedNodes].some(
        (n) =>
          n.nodeType === 1 &&
          !n.classList?.contains('geSmCanvasSbTrack') &&
          !n.classList?.contains('geSmPanelSbTrack') &&
          !n.classList?.contains('geSmPanelSbCover') &&
          !n.classList?.contains('geSmDiagSb') &&
          !n.classList?.contains('geAureusThemeDropdown') &&
          !n.classList?.contains('geAureusWelcomeToast')
      )
    );
    if (!relevant) return;

    if (isAureusActive()) {
      let sawExit = false;
      for (const m of mutations) {
        for (const node of m.addedNodes) {
          if (node.nodeType === 1 && node.matches?.('div.mxPopupMenu.geSmMenu.geSmExit')) {
            if (pendingSnapshot && performance.now() - pendingSnapshot.time < 400) {
              node.remove();
              sawExit = true;
            }
          }
        }
      }

      if (sawExit && pendingSnapshot) {
        const clones = pendingSnapshot.clones;
        pendingSnapshot = null;
        clones.forEach((clone) => {
          document.body.appendChild(clone);
          const anim = clone.animate(
            [{ opacity: 1, scale: 1 }, { opacity: 0, scale: 1 }],
            { duration: 180, easing: 'cubic-bezier(0.25, 0.1, 0.25, 1)', fill: 'forwards' }
          );
          const cleanup = () => { if (clone.parentNode) clone.parentNode.removeChild(clone); };
          anim.onfinish = cleanup;
          anim.oncancel = cleanup;
        });
      }
    }

    if (!menuRafPending) {
      menuRafPending = true;
      requestAnimationFrame(() => {
        menuRafPending = false;
        decorateFusionThemeHead();
        syncAboutDialogThemeLabel();
        if (!isAureusActive()) {
          teardownDialogOverlays();
          document.querySelectorAll('.geSmUnsavedState[data-aureus-orig-text]').forEach((el) => {
            el.textContent = el.dataset.aureusOrigText;
            delete el.dataset.aureusOrigText;
          });
          return;
        }
        const menus = [...document.querySelectorAll('div.mxPopupMenu.geSmMenu:not(.geSmExit):not(.geAureusThemeDropdown)')];
        for (let i = 1; i < menus.length; i++) {
          const dir = menus[i].offsetLeft < menus[i - 1].offsetLeft ? 8.5 : -8.5;
          menus[i].style.transform = `translateX(${dir}px)`;
        }
        document.querySelectorAll('.geSmUnsavedState').forEach((el) => {
          if (/\s*·\s*$/.test(el.textContent)) {
            if (!el.dataset.aureusOrigText) el.dataset.aureusOrigText = el.textContent;
            el.textContent = el.textContent.replace(/\s*·\s*$/, '');
          }
        });
        syncCanvasOverlays();
        syncDialogOverlays();
        scheduleAppMenuUpdateFallback();
      });
    }
  };

  // --------------------------------------------------------------------------
  // 12. Deferred Editor Boot Gate
  // --------------------------------------------------------------------------
  let booted = false;
  const bootAureus = () => {
    if (booted || !document.querySelector('.geDiagramContainer')) return;
    booted = true;
    hookEditorUi();
    installSvgTintHook();
    syncShowScrollBarsClass();
    if (isAureusActive()) {
      applyMacosSelectionColors();
      syncCanvasOverlays();
      syncDialogOverlays();
    }
    maybeShowAureusWelcomeToast();
    window.addEventListener('focus', () => { if (isAureusActive()) applyMacosSelectionColors(); }, { passive: true });
    window.addEventListener('blur', () => { if (isAureusActive()) applyMacosSelectionColors(); }, { passive: true });
    new MutationObserver(handleMenus).observe(document.body, { childList: true, subtree: true });
  };

  let classRafPending = false;
  const start = () => {
    if (!document.body) return;
    ensureRailVisible();

    const waitForEditor = setInterval(() => {
      hookEditorUi();
      if (document.querySelector('.geDiagramContainer')) {
        clearInterval(waitForEditor);
        setTimeout(bootAureus, 150);
      }
    }, 50);

    new MutationObserver(() => {
      if (!booted || classRafPending) return;
      classRafPending = true;
      requestAnimationFrame(() => {
        classRafPending = false;
        hookEditorUi();
        isAureusActive();
        applyMacosSelectionColors();
        syncDialogOverlays();
      });
    }).observe(document.body, { attributes: true, attributeFilter: ['class'] });
  };

  // --------------------------------------------------------------------------
  // 13. Sidebar/Rail Toggle Behavior, EditorUi Hooks & Popup Menu Polish
  // --------------------------------------------------------------------------
  const railCollapsedByUi = new WeakMap();
  const railCloseOnlyUntilByUi = new WeakMap();
  let activeRailButtonKey = null;
  let railClickListenerInstalled = false;

  const safeIsAureusActive = () => {
    try {
      if (typeof isAureusActive === 'function') return !!isAureusActive();
    } catch (_) {}
    const b = document.body;
    return !!(
      b &&
      b.classList.contains('geAureus') &&
      b.classList.contains('geSimpleModern') &&
      !b.classList.contains('geClassic') &&
      localStorage.getItem('.aureus-theme') !== '0'
    );
  };

  const isElementVisible = (el) => {
    if (!el) return false;
    const style = getComputedStyle(el);
    if (style.display === 'none' || style.visibility === 'hidden') return false;
    const rect = el.getBoundingClientRect();
    return rect.width > 0 && rect.height > 0;
  };

  const isSidebarOpenForUi = (ui) => {
    if (ui && typeof ui.isFormatPanelVisible === 'function') {
      return !!ui.isFormatPanelVisible();
    }
    return isElementVisible(document.querySelector('.geFormatContainer'));
  };

  const findRailContainerForElement = (el) => {
    if (!el) return null;
    const explicit = el.closest('.geSmRailBar, [class*="RailBar"], [class*="ToolRail"]');
    if (explicit) return explicit;
    const icon = el.closest('.geSmIcon, button, [role="button"], a');
    const host = icon?.parentElement;
    if (!host) return null;
    const rect = host.getBoundingClientRect();
    if (rect.height > 120 && rect.width <= 140) return host;
    return host.parentElement;
  };

  const setRailDomCollapsed = (collapsed) => {
    const rail =
      document.querySelector('.geSmRailBar') ||
      findRailContainerForElement(document.querySelector('.geSmIcon'));
    if (!rail) return;
    if (collapsed && safeIsAureusActive()) {
      rail.dataset.aureusRailCollapsed = '1';
      rail.style.setProperty('display', 'none', 'important');
    } else {
      delete rail.dataset.aureusRailCollapsed;
      rail.style.removeProperty('display');
    }
  };

  const clearAureusRailState = (ui) => {
    if (ui) {
      railCollapsedByUi.delete(ui);
      railCloseOnlyUntilByUi.delete(ui);
    }
    if (window.__aureusEditorUi) {
      railCollapsedByUi.delete(window.__aureusEditorUi);
      railCloseOnlyUntilByUi.delete(window.__aureusEditorUi);
    }
    activeRailButtonKey = null;
    setRailDomCollapsed(false);
  };

  const isRailOpenForUi = (ui) => {
    const rail =
      document.querySelector('.geSmRailBar') ||
      findRailContainerForElement(document.querySelector('.geSmIcon'));
    if (safeIsAureusActive() && rail?.dataset.aureusRailCollapsed === '1') return false;
    if (isElementVisible(rail)) return true;
    if (ui && typeof ui.isToolRailVisible === 'function') {
      return !!ui.isToolRailVisible();
    }
    return false;
  };

  const getPrototypeChain = (obj) => {
    const chain = [];
    let cur = obj;
    const seen = new Set();
    while (cur && cur !== Object.prototype && !seen.has(cur)) {
      seen.add(cur);
      chain.push(cur);
      cur = Object.getPrototypeOf(cur);
    }
    return chain;
  };

  const wrapRailMethodOnTarget = (target, name, makeWrapper) => {
    if (!target) return;
    const cur = target[name];
    if (typeof cur !== 'function' || cur.__aureusRailWrapped) return;
    const wrapped = makeWrapper(cur);
    wrapped.__aureusRailWrapped = true;
    target[name] = wrapped;
  };

  const getRailButtonKey = (btn) => {
    if (!btn) return '';
    return (
      btn.dataset.aureusRailKey ||
      btn.getAttribute('data-action') ||
      btn.getAttribute('data-panel') ||
      btn.getAttribute('title') ||
      btn.getAttribute('aria-label') ||
      btn.textContent?.trim() ||
      ''
    );
  };

  const isRailButtonActive = (btn, key) => {
    if (!btn) return false;
    if (
      btn.classList.contains('geActive') ||
      btn.classList.contains('mxSelected') ||
      btn.classList.contains('active') ||
      btn.getAttribute('aria-pressed') === 'true' ||
      btn.getAttribute('aria-selected') === 'true'
    ) {
      return true;
    }
    return !!key && activeRailButtonKey === key;
  };

  const installRailButtonBehavior = () => {
    if (railClickListenerInstalled) return;
    railClickListenerInstalled = true;

    const onRailPointer = (event) => {
      if (!safeIsAureusActive()) return;
      const target = event.target instanceof Element ? event.target : null;
      const btn = target?.closest('.geSmIcon, button, [role="button"], a, .geSmRailItem');
      if (!btn) return;

      const rail = findRailContainerForElement(btn);
      if (!rail || !rail.contains(btn)) return;
      // Ignore main horizontal toolbar items; focus on vertical side-rail buttons.
      const rRect = rail.getBoundingClientRect();
      if (rRect.height <= 120 || rRect.width > 140) return;

      const ui = window.__aureusEditorUi;
      const key = getRailButtonKey(btn);
      const sidebarOpen = isSidebarOpenForUi(ui);
      const wasActiveButton = isRailButtonActive(btn, key);

      if (ui) railCollapsedByUi.set(ui, false);
      setRailDomCollapsed(false);

      if (sidebarOpen && wasActiveButton) {
        if (ui) railCloseOnlyUntilByUi.set(ui, performance.now() + 800);
        activeRailButtonKey = null;
      } else {
        if (ui) railCloseOnlyUntilByUi.delete(ui);
        activeRailButtonKey = key || btn;
      }
    };

    document.addEventListener('pointerdown', onRailPointer, true);
    document.addEventListener('click', onRailPointer, true);
  };

  const applyThreeStateToggle = (ui, origToggle, args, wasRail, wasSidebar, isExplicitClose) => {
    const closeOnlyUntil = railCloseOnlyUntilByUi.get(ui) || 0;
    if (isExplicitClose || closeOnlyUntil > performance.now()) {
      railCollapsedByUi.set(ui, false);
      setRailDomCollapsed(false);
      const out = origToggle.apply(ui, args);
      queueMicrotask(() => {
        if ((railCloseOnlyUntilByUi.get(ui) || 0) <= performance.now()) {
          railCloseOnlyUntilByUi.delete(ui);
        }
      });
      ui.updateToolRail?.();
      return out;
    }

    // 1. Rail visible, sidebar hidden -> open sidebar (keep rail visible)
    if (wasRail && !wasSidebar) {
      railCollapsedByUi.set(ui, false);
      setRailDomCollapsed(false);
      const out = origToggle.apply(ui, args);
      ui.updateToolRail?.();
      return out;
    }

    // 2. Both visible -> hide both
    if (wasRail && wasSidebar) {
      railCollapsedByUi.set(ui, true);
      const out = origToggle.apply(ui, args);
      ui.updateToolRail?.();
      setRailDomCollapsed(true);
      return out;
    }

    // 3. Both hidden -> open both
    railCollapsedByUi.set(ui, false);
    setRailDomCollapsed(false);
    ui.setToolRailEnabled?.(true);
    const out = origToggle.apply(ui, args);
    ui.updateToolRail?.();
    return out;
  };

  const installRailCollapseEmulation = (uiInstance = window.__aureusEditorUi) => {
    const targets = [
      ...getPrototypeChain(uiInstance ? Object.getPrototypeOf(uiInstance) : null),
      ...getPrototypeChain(window.EditorUi?.prototype),
    ].filter((t, i, arr) => t && arr.indexOf(t) === i);

    for (const target of targets) {
      wrapRailMethodOnTarget(target, 'isToolRailVisible', (baseVisible) => function (...args) {
        const res = baseVisible.apply(this, args);
        if (!res) return false;
        if (!safeIsAureusActive()) {
          railCollapsedByUi.delete(this);
          return true;
        }
        const collapsed = !!railCollapsedByUi.get(this);
        return !(collapsed && !isSidebarOpenForUi(this));
      });

      const wrapToggle = (origToggle, isFormatPanelFn) => function (...args) {
        if (!safeIsAureusActive()) {
          clearAureusRailState(this);
          return origToggle.apply(this, args);
        }
        const isExplicitClose = isFormatPanelFn && args.length > 0 && args[0] === false;
        const wasSidebar = isSidebarOpenForUi(this);
        const wasRail = isRailOpenForUi(this);
        return applyThreeStateToggle(this, origToggle, args, wasRail, wasSidebar, isExplicitClose);
      };

      wrapRailMethodOnTarget(target, 'toggleSimpleFormatPanel', (orig) => wrapToggle(orig, false));
      wrapRailMethodOnTarget(target, 'toggleFormatPanel', (orig) => wrapToggle(orig, true));

      wrapRailMethodOnTarget(target, 'setToolRailEnabled', (origSetEnabled) => function (...args) {
        if (!safeIsAureusActive()) {
          clearAureusRailState(this);
          return origSetEnabled.apply(this, args);
        }
        const enabled = args.length > 0 ? !!args[0] : true;
        railCollapsedByUi.set(this, !enabled);
        setRailDomCollapsed(!enabled);
        return origSetEnabled.apply(this, args);
      });

      wrapRailMethodOnTarget(target, 'updateSimpleLayout', (origLayout) => function (...args) {
        if (!safeIsAureusActive()) {
          clearAureusRailState(this);
          return origLayout.apply(this, args);
        }
        if (railCollapsedByUi.get(this) && !isSidebarOpenForUi(this)) {
          setRailDomCollapsed(true);
        }
        return origLayout.apply(this, args);
      });
    }
  };

  // Duplicate hookEditorUi, menuRafPending, and handleMenus removed (handled in Sections 11-12).

  installRailButtonBehavior();

  const scheduleAureusUiAttach = () => {
    try {
      hookEditorUi();
      if (window.__aureusEditorUi) {
        installRailCollapseEmulation(window.__aureusEditorUi);
        return;
      }
    } catch (_) {
      return;
    }

    let attempts = 0;
    const timer = setInterval(() => {
      try {
        attempts += 1;
        hookEditorUi();
        if (window.__aureusEditorUi) {
          installRailCollapseEmulation(window.__aureusEditorUi);
          clearInterval(timer);
        } else if (attempts >= 40) {
          clearInterval(timer);
        }
      } catch (_) {
        clearInterval(timer);
      }
    }, 250);
  };

  scheduleAureusUiAttach();

  if (document.body) start();
  else window.addEventListener('DOMContentLoaded', start);

  // --------------------------------------------------------------------------
  // 14. Settings Dialog (.geSmDialog) Disclosure Chevrons & Overlay Scrollbar
  // --------------------------------------------------------------------------
  let dialogSyncState = null;

  const SVG_NS = 'http://www.w3.org/2000/svg';
  const CLOSE_STYLE_ID = 'geAureusCloseStyle';

  const ensureAureusCloseStyle = () => {
    if (document.getElementById(CLOSE_STYLE_ID)) return;
    const style = document.createElement('style');
    style.id = CLOSE_STYLE_ID;
    style.textContent = `
      body.geAureus :is(
        .geDialogClose,
        .geSmClose,
        .geSmDialogClose,
        .geSmPanelClose,
        button[aria-label="Close" i],
        button[aria-label="Fechar" i],
        [role="button"][aria-label="Close" i],
        [role="button"][aria-label="Fechar" i]
      ) {
        border-radius: 9999px !important;
        box-sizing: border-box;
      }
      body.geAureus :is(
        .geDialogClose,
        .geSmClose,
        .geSmDialogClose,
        .geSmPanelClose,
        button[aria-label="Close" i],
        button[aria-label="Fechar" i],
        [role="button"][aria-label="Close" i],
        [role="button"][aria-label="Fechar" i]
      ):hover {
        border-radius: 50% !important;
        background: rgba(255, 255, 255, 0.12) !important;
      }
      body.geAureus :is(
        .geDialogClose,
        .geSmClose,
        .geSmDialogClose,
        .geSmPanelClose,
        button[aria-label="Close" i],
        button[aria-label="Fechar" i],
        [role="button"][aria-label="Close" i],
        [role="button"][aria-label="Fechar" i]
      ):active,
      body.geAureus [data-aureus-close-pressed="1"] {
        border-radius: 50% !important;
        background: rgba(255, 255, 255, 0.22) !important;
      }
    `;
    (document.head || document.documentElement).appendChild(style);
  };

  const findDialogCloseButton = (dialog) => {
    if (!dialog) return null;
    const direct = dialog.querySelector(
      '.geSmClose, .geDialogClose, .geSmDialogClose, [class*="CloseBtn"], [class*="close-btn"], button[aria-label*="close" i], button[aria-label*="fechar" i], [role="button"][aria-label*="close" i], [role="button"][aria-label*="fechar" i]'
    );
    if (direct) return direct;

    const header = dialog.querySelector('.geSmDialogHead, .geDialogTitle, .geSmFormHead') || dialog.firstElementChild;
    if (!header) return null;
    const dr = dialog.getBoundingClientRect();
    const candidates = [...header.querySelectorAll('button, [role="button"], span, div')].filter((el) => {
      if (el === header || el.closest('.geSmFormBody')) return false;
      const r = el.getBoundingClientRect();
      if (r.width < 14 || r.width > 48 || r.height < 14 || r.height > 48) return false;
      const nearTopRight = r.top - dr.top < 72 && dr.right - r.right < 72;
      const hasSvg = !!el.querySelector('svg');
      const txt = (el.textContent || '').trim();
      return nearTopRight && (hasSvg || txt === '×' || txt === '✕' || txt === 'x');
    });
    return candidates.at(-1) || null;
  };

  const getDialogSectionOpenState = (btn) => {
    const head = btn.closest('.geSmSectionHead');
    let cur = head?.nextElementSibling;
    let sawContent = false;

    while (cur && !cur.classList?.contains('geSmSectionHead')) {
      if (cur.nodeType === 1) {
        sawContent = true;
        const cs = getComputedStyle(cur);
        if (cs.display !== 'none' && cs.visibility !== 'hidden' && cur.offsetHeight > 0) {
          return true;
        }
      }
      cur = cur.nextElementSibling;
    }

    if (sawContent) return false;
    if (btn.hasAttribute('aria-expanded')) return btn.getAttribute('aria-expanded') === 'true';
    return btn.classList.contains('geExpanded');
  };

  const ensureDialogChevronGlyph = (btn) => {
    let glyph = btn.querySelector('.geSmSfGlyph');
    if (!glyph) {
      glyph = document.createElement('span');
      glyph.className = 'geSmSfGlyph';

      const svg = document.createElementNS(SVG_NS, 'svg');
      svg.setAttribute('viewBox', '0 0 12 12');
      svg.setAttribute('width', '12');
      svg.setAttribute('height', '12');
      svg.style.display = 'block';
      svg.style.overflow = 'visible';

      const path = document.createElementNS(SVG_NS, 'path');
      path.setAttribute('d', 'M2.5 4.25L6 7.75L9.5 4.25');
      path.setAttribute('fill', 'none');
      path.setAttribute('stroke', 'currentColor');
      path.setAttribute('stroke-width', '1.6');
      path.setAttribute('stroke-linecap', 'round');
      path.setAttribute('stroke-linejoin', 'round');

      svg.appendChild(path);
      glyph.appendChild(svg);
      btn.appendChild(glyph);
    }

    btn.dataset.expanded = String(getDialogSectionOpenState(btn));
  };

  const teardownDialogOverlays = () => {
    if (!dialogSyncState) return;
    const {
      body, onScroll, onClick,
      onThumbDown, onBarDown, onWinMove, onWinUp,
      closeBtn, onCloseDown, onCloseRelease,
      ro, mo, bar
    } = dialogSyncState;
    body?.removeEventListener('scroll', onScroll);
    body?.removeEventListener('click', onClick, true);
    bar?.firstElementChild?.removeEventListener('pointerdown', onThumbDown);
    bar?.removeEventListener('pointerdown', onBarDown);
    if (onWinMove) window.removeEventListener('pointermove', onWinMove, true);
    if (onWinUp) window.removeEventListener('pointerup', onWinUp, true);
    if (closeBtn && onCloseDown) closeBtn.removeEventListener('pointerdown', onCloseDown, true);
    if (onCloseRelease) {
      window.removeEventListener('pointerup', onCloseRelease, true);
      window.removeEventListener('pointercancel', onCloseRelease, true);
    }
    if (closeBtn) delete closeBtn.dataset.aureusClosePressed;
    ro?.disconnect();
    mo?.disconnect();
    bar?.remove();
    dialogSyncState = null;
  };

  const syncDialogOverlays = () => {
    if (!isAureusActive()) {
      teardownDialogOverlays();
      return;
    }

    const dialog = document.querySelector('.geDialog.geSmDialog');
    const body = dialog?.querySelector('.geSmFormBody');
    if (!dialog || !body) {
      teardownDialogOverlays();
      return;
    }

    ensureAureusCloseStyle();

    if (!dialogSyncState || dialogSyncState.dialog !== dialog || dialogSyncState.body !== body) {
      teardownDialogOverlays();
      dialog.querySelectorAll('.geSmDiagSb').forEach((n) => n.remove());

      const bar = document.createElement('div');
      bar.className = 'geSmDiagSb';
      bar.style.cssText = `
        position: absolute; right: 8px; width: 6px;
        border-radius: 9999px; background: transparent;
        pointer-events: auto; z-index: 2147483647; display: none;
      `;

      const thumb = document.createElement('div');
      thumb.style.cssText = `
        width: 100%; border-radius: 9999px; box-sizing: border-box;
        background: rgba(255, 255, 255, 0.35); cursor: grab;
        transform: translate3d(0, 0, 0); will-change: transform;
      `;
      bar.appendChild(thumb);

      if (getComputedStyle(dialog).position === 'static') dialog.style.position = 'relative';
      dialog.appendChild(bar);

      const syncChevrons = () => {
        body.querySelectorAll('.geSmSectionHead .geSmSettingsToggle').forEach(ensureDialogChevronGlyph);
      };

      const syncThumb = () => {
        const max = body.scrollHeight - body.clientHeight;
        if (max <= 2 || body.clientHeight <= 0) {
          bar.style.display = 'none';
          return;
        }

        const dr = dialog.getBoundingClientRect();
        const br = body.getBoundingClientRect();
        const top = Math.max(8, Math.round(br.top - dr.top + 4));
        const height = Math.max(32, Math.round(Math.min(br.height - 8, dr.height - top - 8)));

        bar.style.display = 'block';
        bar.style.top = `${top}px`;
        bar.style.height = `${height}px`;

        const thumbH = Math.max(28, Math.round((body.clientHeight / body.scrollHeight) * height));
        const travel = Math.max(0, height - thumbH);
        const y = Math.round((body.scrollTop / max) * travel);

        thumb.style.height = `${thumbH}px`;
        thumb.style.transform = `translate3d(0, ${y}px, 0)`;
      };

      let dragging = false;
      let dragStartY = 0;
      let dragStartScroll = 0;

      const onThumbDown = (e) => {
        if (e.button !== 0) return;
        const max = body.scrollHeight - body.clientHeight;
        if (max <= 2) return;
        e.preventDefault();
        e.stopPropagation();
        dragging = true;
        dragStartY = e.clientY;
        dragStartScroll = body.scrollTop;
        thumb.style.cursor = 'grabbing';
      };

      const onBarDown = (e) => {
        if (e.button !== 0 || e.target === thumb) return;
        const max = body.scrollHeight - body.clientHeight;
        if (max <= 2) return;
        e.preventDefault();
        e.stopPropagation();
        const tr = bar.getBoundingClientRect();
        const thumbH = thumb.getBoundingClientRect().height || 28;
        const travel = Math.max(1, tr.height - thumbH);
        const ratio = Math.max(0, Math.min(1, (e.clientY - tr.top - thumbH / 2) / travel));
        body.scrollTop = ratio * max;
        syncThumb();
      };

      const onWinMove = (e) => {
        if (!dragging) return;
        const max = body.scrollHeight - body.clientHeight;
        if (max <= 2) return;
        const tr = bar.getBoundingClientRect();
        const thumbH = thumb.getBoundingClientRect().height || 28;
        const travel = Math.max(1, tr.height - thumbH);
        body.scrollTop = dragStartScroll + ((e.clientY - dragStartY) / travel) * max;
        syncThumb();
      };

      const onWinUp = () => {
        if (!dragging) return;
        dragging = false;
        thumb.style.cursor = 'grab';
      };

      const closeBtn = findDialogCloseButton(dialog);
      const onCloseDown = (e) => {
        if (e.button !== 0 || !closeBtn) return;
        closeBtn.dataset.aureusClosePressed = '1';
      };
      const onCloseRelease = () => {
        if (closeBtn) delete closeBtn.dataset.aureusClosePressed;
      };

      const onScroll = () => syncThumb();
      const onClick = (e) => {
        if (!e.target.closest('.geSmSettingsToggle')) return;
        queueMicrotask(() => requestAnimationFrame(() => {
          syncChevrons();
          syncThumb();
        }));
      };

      thumb.addEventListener('pointerdown', onThumbDown);
      bar.addEventListener('pointerdown', onBarDown);
      window.addEventListener('pointermove', onWinMove, true);
      window.addEventListener('pointerup', onWinUp, true);
      if (closeBtn) closeBtn.addEventListener('pointerdown', onCloseDown, true);
      window.addEventListener('pointerup', onCloseRelease, true);
      window.addEventListener('pointercancel', onCloseRelease, true);
      body.addEventListener('scroll', onScroll, { passive: true });
      body.addEventListener('click', onClick, true);

      const ro = new ResizeObserver(() => {
        syncChevrons();
        syncThumb();
      });
      ro.observe(dialog);
      ro.observe(body);

      const mo = new MutationObserver(() => {
        syncChevrons();
        syncThumb();
      });
      mo.observe(body, {
        subtree: true,
        attributes: true,
        attributeFilter: ['class', 'aria-expanded', 'style'],
        childList: true
      });

      dialogSyncState = {
        dialog, body, bar, thumb, closeBtn,
        onScroll, onClick, onThumbDown, onBarDown, onWinMove, onWinUp,
        onCloseDown, onCloseRelease,
        ro, mo, syncChevrons, syncThumb
      };
    }

    dialogSyncState.syncChevrons();
    dialogSyncState.syncThumb();
  };
})();
