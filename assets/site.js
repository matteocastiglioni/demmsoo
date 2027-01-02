// Shared site behavior: theme switcher, background dot grid, copyright year.
// Loaded with defer on pages that have a theme toggle or the #bg canvas.
(function () {
    const root = document.documentElement;
    const toggle = document.getElementById('themeToggle');
    let onTheme = null;

    // Theme switcher: default light, persisted in localStorage
    if (toggle) {
        const icon = toggle.querySelector('.icon');
        const label = toggle.querySelector('.label');
        const moon = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M21 12.79A9 9 0 1 1 11.21 3 7 7 0 0 0 21 12.79z"/></svg>';
        const sun = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M4.93 19.07l1.41-1.41M17.66 6.34l1.41-1.41"/></svg>';

        const apply = (theme) => {
            root.setAttribute('data-theme', theme);
            const dark = theme === 'dark';
            icon.innerHTML = dark ? sun : moon;
            label.textContent = dark ? 'Light' : 'Dark';
            toggle.setAttribute('aria-label', dark ? 'Switch to light theme' : 'Switch to dark theme');
            if (onTheme) onTheme();
        };

        apply(root.getAttribute('data-theme') || 'light');

        toggle.addEventListener('click', () => {
            const next = root.getAttribute('data-theme') === 'dark' ? 'light' : 'dark';
            apply(next);
            localStorage.setItem('demmsoo-theme', next);
        });
    }

    // Keep the copyright year current without editing the page every year
    const year = document.getElementById('copyright-year');
    if (year) year.textContent = new Date().getFullYear();

    // Background: interactive dot grid, masked behind the text column and faded out after the hero
    const bg = document.getElementById('bg');
    if (!bg) return;

    const reducedMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
    const canvas = document.createElement('canvas');
    bg.appendChild(canvas);
    const ctx = canvas.getContext('2d');
    let w = 0, h = 0, dpr = 1;
    let dots = [];
    let raf = 0;
    let running = true;
    const spacing = 28;
    const radius = 150;
    const pointer = { x: -9999, y: -9999 };

    function palette() {
        const dark = document.documentElement.getAttribute('data-theme') === 'dark';
        return dark
            ? { ink: [232, 232, 227], green: [78, 201, 107] }
            : { ink: [23, 24, 28], green: [78, 201, 107] };
    }

    function resize() {
        dpr = Math.min(window.devicePixelRatio || 1, 1.5);
        w = window.innerWidth;
        h = window.innerHeight;
        canvas.width = Math.floor(w * dpr);
        canvas.height = Math.floor(h * dpr);
        canvas.style.width = w + 'px';
        canvas.style.height = h + 'px';
        ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
        seed();
    }

    function seed() {
        dots = [];
        const cols = Math.ceil(w / spacing) + 1;
        const rows = Math.ceil(h / spacing) + 1;
        for (let r = 0; r < rows; r++) {
            for (let c = 0; c < cols; c++) {
                dots.push({ x: c * spacing, y: r * spacing, s: 0 });
            }
        }
    }

    function draw() {
        const p = palette();
        const dark = document.documentElement.getAttribute('data-theme') === 'dark';
        const baseAlpha = dark ? 0.14 : 0.10;
        const centerX = w / 2;
        const halfCol = Math.min(400, w / 2 - 24) + 48;
        const heroH = Math.max(420, window.innerHeight * 0.85);
        const heroFade = Math.max(0, 1 - window.scrollY / heroH);
        ctx.clearRect(0, 0, w, h);
        if (heroFade <= 0.001) return;
        for (const d of dots) {
            const dx = d.x - pointer.x;
            const dy = d.y - pointer.y;
            const dist = Math.sqrt(dx * dx + dy * dy);
            let target = 0;
            if (dist < radius) {
                const t = 1 - dist / radius;
                target = t * t;
            }
            d.s += (target - d.s) * 0.14;
            const s = d.s;
            const r = 1.1 + s * 1.9;
            const cr = p.ink[0] + (p.green[0] - p.ink[0]) * s;
            const cg = p.ink[1] + (p.green[1] - p.ink[1]) * s;
            const cb = p.ink[2] + (p.green[2] - p.ink[2]) * s;
            let mask = 1;
            const dxc = Math.abs(d.x - centerX);
            if (dxc < halfCol) {
                const t = dxc / halfCol;
                mask = 0.10 + 0.90 * t * t;
            }
            const a = (baseAlpha * mask + s * (0.9 - baseAlpha * mask)) * heroFade;
            if (a <= 0.001) continue;
            ctx.fillStyle = 'rgba(' + (cr | 0) + ',' + (cg | 0) + ',' + (cb | 0) + ',' + a + ')';
            ctx.beginPath();
            ctx.arc(d.x, d.y, r, 0, Math.PI * 2);
            ctx.fill();
        }
    }

    function step() {
        if (!running) return;
        draw();
        raf = requestAnimationFrame(step);
    }

    function onMove(e) {
        pointer.x = e.clientX;
        pointer.y = e.clientY;
        if (reducedMotion.matches) {
            for (const d of dots) {
                const dx = d.x - pointer.x;
                const dy = d.y - pointer.y;
                const dist = Math.sqrt(dx * dx + dy * dy);
                d.s = dist < radius ? Math.pow(1 - dist / radius, 2) : 0;
            }
            draw();
        }
    }

    function onLeave() {
        pointer.x = -9999;
        pointer.y = -9999;
        if (reducedMotion.matches) {
            for (const d of dots) d.s = 0;
            draw();
        }
    }

    function onVis() {
        if (document.hidden) {
            running = false;
            cancelAnimationFrame(raf);
        } else if (!reducedMotion.matches) {
            running = true;
            raf = requestAnimationFrame(step);
        }
    }

    function onScroll() {
        if (reducedMotion.matches) draw();
    }

    onTheme = function () {
        if (reducedMotion.matches) draw();
    };

    resize();
    if (reducedMotion.matches) draw();
    else raf = requestAnimationFrame(step);

    window.addEventListener('pointermove', onMove, { passive: true });
    window.addEventListener('pointerleave', onLeave);
    window.addEventListener('resize', resize);
    window.addEventListener('scroll', onScroll, { passive: true });
    document.addEventListener('visibilitychange', onVis);
})();
