const port = Number(process.env.CMUX_AGENT_UI_PORT ?? 7739);
const base = `http://127.0.0.1:${port}`;

const page = await fetch(`${base}/gallery`);
if (!page.ok) throw new Error(`/gallery returned ${page.status}`);
const html = await page.text();
if (!html.includes('<div id="root"></div>')) throw new Error("/gallery did not return the app shell");
// Path-token serving (#7723) emits relative asset URLs under a <base href>, so
// resolve the module script the way the browser does.
const baseHref = html.match(/<base href="([^"]*)">/)?.[1];
const scriptSrc = html.match(/<script type="module" src="([^"]+)"><\/script>/)?.[1];
if (baseHref === undefined || scriptSrc === undefined) {
  throw new Error("/gallery shell has no <base href> or module script");
}
const scriptPath = new URL(scriptSrc, new URL(baseHref, `${base}/gallery`)).pathname;
if (scriptPath !== "/gallery.js") {
  throw new Error(`/gallery shell loads ${scriptPath}, not /gallery.js`);
}

const galleryBundle = await fetch(`${base}/gallery.js`);
if (!galleryBundle.ok) throw new Error(`/gallery.js returned ${galleryBundle.status}`);
const galleryJs = await galleryBundle.text();
if (!galleryJs.includes("Agent Chat Gallery")) throw new Error("gallery bundle did not contain the gallery marker");

const appBundle = await fetch(`${base}/app.js`);
if (!appBundle.ok) throw new Error(`/app.js returned ${appBundle.status}`);
const appJs = await appBundle.text();
if (appJs.includes("Agent Chat Gallery")) throw new Error("app bundle still contains the gallery marker");

console.log("gallery smoke: OK");

export {};
