/* global msal, APP_CONFIG */
(() => {
  const cfg = window.APP_CONFIG;
  const $ = (id) => document.getElementById(id);

  if (typeof msal === "undefined" || !cfg) {
    $("status").textContent = "The sign-in library or the app configuration failed to load. Reload the page.";
    $("status").className = "error";
    $("login-btn").disabled = true;
    return;
  }

  // ---- Google Analytics 4 ----
  window.dataLayer = window.dataLayer || [];
  function gtag() { window.dataLayer.push(arguments); }
  window.gtag = gtag;
  if (cfg.gaMeasurementId) {
    const s = document.createElement("script");
    s.async = true;
    s.src = `https://www.googletagmanager.com/gtag/js?id=${cfg.gaMeasurementId}`;
    document.head.appendChild(s);
    gtag("js", new Date());
    gtag("config", cfg.gaMeasurementId);
  }
  const track = (name, params = {}) => gtag("event", name, params);

  // ---- Microsoft Entra ID sign-in (MSAL) ----
  const scopes = [`api://${cfg.clientId}/access_as_user`];
  const msalApp = new msal.PublicClientApplication({
    auth: {
      clientId: cfg.clientId,
      authority: `https://login.microsoftonline.com/${cfg.tenantId}`,
      redirectUri: window.location.origin + "/",
    },
    cache: { cacheLocation: "sessionStorage" },
  });

  let account = null;

  async function getToken() {
    try {
      const res = await msalApp.acquireTokenSilent({ scopes, account });
      return res.accessToken;
    } catch {
      const res = await msalApp.acquireTokenPopup({ scopes, account });
      return res.accessToken;
    }
  }

  async function api(path, options = {}) {
    const token = await getToken();
    const res = await fetch(`${cfg.apiUrl}${path}`, {
      ...options,
      headers: { ...(options.headers || {}), Authorization: `Bearer ${token}`, "content-type": "application/json" },
    });
    if (!res.ok) {
      const body = await res.json().catch(() => ({}));
      throw new Error(body.error || `Request failed (${res.status})`);
    }
    return res.json();
  }

  function setStatus(msg, isError = false) {
    const el = $("status");
    el.textContent = msg;
    el.className = isError ? "error" : "";
  }

  function render(signedIn) {
    $("signed-out").hidden = signedIn;
    $("signed-in").hidden = !signedIn;
    $("login-btn").hidden = signedIn;
    $("logout-btn").hidden = !signedIn;
    $("user-name").textContent = signedIn ? account.name || account.username : "";
  }

  async function loadGallery() {
    const { photos } = await api("/photos");
    const gallery = $("gallery");
    gallery.replaceChildren();
    if (!photos.length) {
      gallery.textContent = "No photos yet. Upload your first one!";
      return photos;
    }
    for (const p of photos) {
      const card = document.createElement("figure");
      const img = document.createElement("img");
      img.src = p.url;
      img.alt = p.filename;
      img.loading = "lazy";
      const cap = document.createElement("figcaption");
      const name = document.createElement("span");
      name.textContent = p.filename;
      const del = document.createElement("button");
      del.type = "button";
      del.className = "secondary small";
      del.textContent = "Delete";
      del.addEventListener("click", async () => {
        del.disabled = true;
        try {
          await api(`/photos/${encodeURIComponent(p.photoId)}`, { method: "DELETE" });
          track("delete_photo");
          await loadGallery();
        } catch (e) {
          setStatus(e.message, true);
          del.disabled = false;
        }
      });
      cap.append(name, del);
      card.append(img, cap);
      gallery.append(card);
    }
    return photos;
  }

  async function onSignedIn() {
    render(true);
    try {
      await loadGallery();
      track("view_gallery");
    } catch (e) {
      setStatus(e.message, true);
    }
  }

  $("login-btn").addEventListener("click", async () => {
    try {
      const res = await msalApp.loginPopup({ scopes });
      account = res.account;
      msalApp.setActiveAccount(account);
      track("login", { method: "microsoft_entra_id" });
      await onSignedIn();
    } catch (e) {
      setStatus(e.message, true);
    }
  });

  $("logout-btn").addEventListener("click", () => {
    track("logout");
    msalApp.logoutPopup({ account }).then(() => {
      account = null;
      render(false);
    });
  });

  $("upload-form").addEventListener("submit", async (event) => {
    event.preventDefault();
    const file = $("file-input").files[0];
    if (!file) return;
    if (file.size > 5 * 1024 * 1024) {
      setStatus("File is larger than 5 MB.", true);
      return;
    }
    $("upload-btn").disabled = true;
    try {
      setStatus("Requesting upload link...");
      const { uploadUrl, photoId } = await api("/photos/upload-url", {
        method: "POST",
        body: JSON.stringify({ filename: file.name, contentType: file.type }),
      });

      setStatus("Uploading to S3...");
      const put = await fetch(uploadUrl, { method: "PUT", headers: { "content-type": file.type }, body: file });
      if (!put.ok) throw new Error(`Upload failed (${put.status})`);
      track("upload_photo", { file_type: file.type, file_size_kb: Math.round(file.size / 1024) });

      // The S3 event triggers a Lambda that writes the metadata; wait until it shows up.
      setStatus("Processing...");
      for (let i = 0; i < 10; i++) {
        const photos = await loadGallery();
        if (photos.some((p) => p.photoId === photoId)) break;
        await new Promise((r) => setTimeout(r, 1500));
      }
      setStatus("Done!");
      $("upload-form").reset();
    } catch (e) {
      setStatus(e.message, true);
    } finally {
      $("upload-btn").disabled = false;
    }
  });

  // ---- init ----
  msalApp.initialize().then(async () => {
    const accounts = msalApp.getAllAccounts();
    if (accounts.length) {
      account = accounts[0];
      msalApp.setActiveAccount(account);
      await onSignedIn();
    } else {
      render(false);
    }
  });
})();
