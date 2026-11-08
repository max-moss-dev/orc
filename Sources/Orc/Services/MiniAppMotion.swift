import Foundation

/// `OrcUI.motion`: spring animations for chat-built apps, appended to `vendor/orc-ui.js`. The springs are simulated
/// (response and damping, like SwiftUI's) and played with the Web Animations API, so they can overshoot and settle the
/// way Apple's do and work in every web view Orc runs in. Respects prefers-reduced-motion.
enum MiniAppMotion {
    static let source = #"""
/* Orc motion: springs for Orc apps. OrcUI.motion.enter / exit / pop / stagger / to / number / flip, OrcUI.Presence. */
(function (w) {
  var UI = w.OrcUI || (w.OrcUI = {});
  var PRESETS = {
    smooth: { response: 0.38, damping: 1 },     // steady, no overshoot: slides, layout changes
    snappy: { response: 0.3, damping: 0.86 },   // quick, barely settles: dismissing, small changes
    bouncy: { response: 0.46, damping: 0.7 },   // a short overshoot: things opening toward the user
    gentle: { response: 0.4, damping: 0.8 }     // soft: content arriving, lists
  };
  var cache = {};
  function reduced() { return !!(w.matchMedia && w.matchMedia('(prefers-reduced-motion: reduce)').matches); }
  function spec(preset) { return typeof preset === 'object' && preset ? preset : PRESETS[preset] || PRESETS.gentle; }

  /// Samples a unit spring (0 to 1) at 60 fps until it rests: [values, duration ms].
  function curve(preset) {
    var s = spec(preset), key = s.response + '/' + s.damping;
    if (cache[key]) return cache[key];
    var omega = 2 * Math.PI / s.response, x = 0, v = 0, t = 0, step = 1 / 60, sub = 20, dt = step / sub, out = [0];
    while (t < 3) {
      for (var i = 0; i < sub; i++) { var a = -omega * omega * (x - 1) - 2 * s.damping * omega * v; v += a * dt; x += v * dt; }
      t += step; out.push(x);
      if (t > 0.12 && Math.abs(1 - x) < 0.002 && Math.abs(v) < 0.02) break;
    }
    out[out.length - 1] = 1;
    return (cache[key] = [out, Math.round(t * 1000)]);
  }

  var UNITS = { x: 'px', y: 'px', scale: '', rotate: 'deg', blur: 'px', opacity: '' };
  function lerp(a, b, p) { return a + (b - a) * p; }
  function frame(from, to, p) {
    var f = {}, transform = [], filter = [];
    var x = lerp(from.x || 0, to.x || 0, p), y = lerp(from.y || 0, to.y || 0, p);
    if ('x' in from || 'x' in to || 'y' in from || 'y' in to) transform.push('translate(' + x + 'px,' + y + 'px)');
    if ('scale' in from || 'scale' in to) transform.push('scale(' + lerp(from.scale == null ? 1 : from.scale, to.scale == null ? 1 : to.scale, p) + ')');
    if ('rotate' in from || 'rotate' in to) transform.push('rotate(' + lerp(from.rotate || 0, to.rotate || 0, p) + 'deg)');
    if (transform.length) f.transform = transform.join(' ');
    if ('blur' in from || 'blur' in to) filter.push('blur(' + Math.max(0, lerp(from.blur || 0, to.blur || 0, p)) + 'px)');
    if (filter.length) f.filter = filter.join(' ');
    if ('opacity' in from || 'opacity' in to) f.opacity = Math.max(0, Math.min(1, lerp(from.opacity == null ? 1 : from.opacity, to.opacity == null ? 1 : to.opacity, p)));
    for (var k in to) if (!(k in UNITS) && typeof to[k] === 'number') f[k] = lerp(from[k] || 0, to[k], p) + 'px';
    return f;
  }

  /// Animates an element between two states on a spring. States use x, y (px), scale, rotate (deg), blur (px), opacity,
  /// or any other numeric CSS length (width, height, top...). Resolves when it settles.
  function to(el, from, target, options) {
    options = options || {};
    if (!el || !el.animate) return Promise.resolve();
    if (reduced()) { Object.assign(el.style, frame(from, target, 1)); return Promise.resolve(); }
    var c = curve(options.preset || 'gentle'), values = c[0];
    var frames = values.map(function (p) { return frame(from, target, p); });
    if (el._orcMotion) el._orcMotion.cancel();
    // backwards: the start state holds during a delay, and when it ends the element's own CSS takes over again.
    var anim = el.animate(frames, { duration: c[1], delay: options.delay || 0, easing: 'linear', fill: options.fill || 'backwards' });
    el._orcMotion = anim;
    return anim.finished.then(function () {}, function () {});
  }

  var motion = {
    presets: PRESETS,
    reduced: reduced,
    curve: curve,
    to: to,
    /// Arrives: rises a few px, sharpens from a slight blur and scale. For content, cards, list items, panels.
    enter: function (el, o) {
      o = o || {};
      return to(el, { opacity: 0, y: o.y == null ? 8 : o.y, x: o.x || 0, scale: o.scale == null ? 0.98 : o.scale, blur: o.blur == null ? 4 : o.blur },
        { opacity: 1, y: 0, x: 0, scale: 1, blur: 0 }, { preset: o.preset || 'gentle', delay: o.delay });
    },
    /// Leaves quickly, without a bounce. Remove the element after the promise resolves.
    exit: function (el, o) {
      o = o || {};
      return to(el, { opacity: 1, y: 0, scale: 1, blur: 0 }, { opacity: 0, y: o.y == null ? -4 : o.y, scale: o.scale == null ? 0.98 : o.scale, blur: o.blur == null ? 3 : o.blur },
        { preset: o.preset || 'snappy', delay: o.delay, fill: 'forwards' });
    },
    /// Opens toward the user with a small overshoot: popovers, menus, sheets, toasts. Set transform-origin on the element.
    pop: function (el, o) {
      o = o || {};
      return to(el, { opacity: 0, scale: o.scale == null ? 0.9 : o.scale, y: o.y || 0, blur: 2 }, { opacity: 1, scale: 1, y: 0, blur: 0 },
        { preset: o.preset || 'bouncy', delay: o.delay });
    },
    /// enter() for each element, 30 ms apart, for at most the first `max` (default 8); the rest arrive with the last.
    stagger: function (els, o) {
      o = o || {};
      var list = Array.prototype.slice.call(els || []), step = o.step == null ? 30 : o.step, max = o.max || 8;
      return Promise.all(list.map(function (el, i) { return motion.enter(el, Object.assign({}, o, { delay: (o.delay || 0) + Math.min(i, max) * step })); }));
    },
    /// Springs a number shown in `el` from its current value to `value`. format(n) returns the text.
    number: function (el, value, o) {
      o = o || {};
      var from = el._orcValue == null ? (o.from == null ? value : o.from) : el._orcValue;
      var format = o.format || function (n) { return Math.round(n).toLocaleString(); };
      el._orcValue = value;
      if (reduced() || from === value) { el.textContent = format(value); return Promise.resolve(); }
      var c = curve(o.preset || 'smooth'), values = c[0], start = performance.now(), token = {};
      el._orcNumber = token;
      return new Promise(function (resolve) {
        (function tick(now) {
          if (el._orcNumber !== token) return resolve();
          var i = Math.min(values.length - 1, Math.floor((now - start) / (1000 / 60)));
          el.textContent = format(from + (value - from) * values[i]);
          if (i < values.length - 1) requestAnimationFrame(tick); else resolve();
        })(start);
      });
    },
    /// Smoothly moves the children of `container` to their new places after `change()` rearranges them (FLIP).
    /// Children need stable identity (keys); new children enter, removed ones are already gone.
    flip: function (container, change, o) {
      o = o || {};
      var before = new Map();
      Array.prototype.forEach.call(container.children, function (el) { before.set(el, el.getBoundingClientRect()); });
      var result = change();
      var run = function () {
        Array.prototype.forEach.call(container.children, function (el) {
          var r = before.get(el), now = el.getBoundingClientRect();
          if (!r) { motion.enter(el, { preset: 'gentle' }); return; }
          var dx = r.left - now.left, dy = r.top - now.top;
          if (Math.abs(dx) > 0.5 || Math.abs(dy) > 0.5) to(el, { x: dx, y: dy }, { x: 0, y: 0 }, { preset: o.preset || 'smooth', fill: 'none' });
        });
      };
      if (result && result.then) return result.then(function () { requestAnimationFrame(run); });
      requestAnimationFrame(run);
      return Promise.resolve();
    }
  };
  UI.motion = motion;

  // Preact helpers, when the UI library is loaded.
  if (UI.h && UI.useRef) {
    var h = UI.h, useRef = UI.useRef, useState = UI.useState, useLayoutEffect = UI.useLayoutEffect || UI.useEffect;
    /// Runs motion.enter on the element when the component mounts: const ref = OrcUI.useEnter({ delay: 60 }).
    UI.useEnter = function (o) {
      var ref = useRef(null);
      useLayoutEffect(function () { if (ref.current) motion.enter(ref.current, o); }, []);
      return ref;
    };
    /// Shows its children while `show` is true, springing them in and keeping them until their exit has played.
    /// <${Presence} show=${open} kind="pop" class="ui-popover">...</>  kind: enter (default) or pop.
    UI.Presence = function (props) {
      var ref = useRef(null), state = useState(!!props.show), mounted = state[0], setMounted = state[1];
      useLayoutEffect(function () {
        if (props.show) { if (!mounted) setMounted(true); return; }
        if (mounted && ref.current) motion.exit(ref.current, props.exit).then(function () { setMounted(false); });
        else setMounted(false);
      }, [props.show]);
      useLayoutEffect(function () {
        if (props.show && mounted && ref.current) (props.kind === 'pop' ? motion.pop : motion.enter)(ref.current, props.enter);
      }, [props.show, mounted]);
      if (!mounted) return null;
      var rest = {};
      for (var k in props) if (['show', 'kind', 'enter', 'exit', 'as', 'children'].indexOf(k) < 0) rest[k] = props[k];
      rest.ref = ref;
      return h(props.as || 'div', rest, props.children);
    };
  }
})(window);
"""#
}
