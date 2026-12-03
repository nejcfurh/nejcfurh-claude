// Plan for a scrollytelling page: hero → a pinned milestone track (its circle
// opens ~0.45 H in, then a counter runs 2.4 s) → a stats section with bars
// that reveal in view → ends centred on the closing figures section.
// The speeds are the ones tuned for a real page of that shape; swap the URL
// and anchors, keep the numbers as a starting point.
//
// node scroll-capture.mjs --plan scrollytelling.plan.mjs --mode capture --out out.mp4
export default {
  url: 'https://example.com/',
  // CSS viewport × scale = output size. 1280×720 at 1.5 → 1920×1080 keeps a
  // laptop-laid-out hero's illustration beside its title; at 1920 CSS px they
  // sat too far apart.
  viewport: { width: 1280, height: 720, scale: 1.5 },
  fps: 60,
  // A string is a CSS selector; { expr } is page-side JS returning an Element.
  anchors: {
    milestone: '#milestone',
    bars: { expr: "document.querySelector('#figures').previousElementSibling" },
    figures: '#figures'
  },
  // g: { <anchor>: { top, height }, scrollHeight, innerHeight, … }
  // env: { W, H, DSF, FPS, K: H / 1080, minSpeed }
  plan: (g, { H, K }) => {
    const pinStart = g.milestone.top;
    const pinEnd = g.milestone.top + g.milestone.height - H;
    // The counter starts ~0.45 H after the track pins and runs 2.4 s, so the
    // pinned stretch stays slow enough to land it on screen.
    const arrival = 0.45 * H;
    const yEnd = Math.round(g.figures.top + g.figures.height / 2 - H / 2);
    // Speeds were tuned on a 1080 px viewport: K keeps the pace per screen.
    const s = (v) => v * K;
    return {
      holdStart: 1.6,
      holdEnd: 3.0,
      yEnd,
      points: [
        [0, s(60)],
        [360, s(620)],
        [pinStart - 200, s(620)],
        [pinStart + arrival, s(520)],
        [pinStart + arrival + 300, s(430)],
        [pinEnd - 300, s(430)],
        [pinEnd, s(560)],
        [g.bars.top - 300, s(560)],
        [g.bars.top + 200, s(460)],
        // The bars section ends ~200 px before yEnd: ease straight out of it.
        [g.bars.top + g.bars.height - 200, s(460)],
        [yEnd - 100, s(150)],
        [yEnd, s(60)]
      ]
    };
  }
};
