import { t } from "./i18n.js";

const choices = {
  layout: ["classic", "modern"],
  palette: ["classic", "jade", "indigo", "midnight"],
  mode: ["light", "dark", "system"],
  density: ["standard", "compact"],
};

export function appearanceKey({ user, workspace }) {
  const prefix = "billdesk.appearance.v1.";
  if (user.appearance_id) return prefix + user.appearance_id;
  const domain = workspace?.domain || workspace?.web_origin;
  const account = user.id ?? user.email;
  if (!domain || !account) return null;
  return prefix + "legacy." + JSON.stringify([domain, account]);
}

export function appearanceFor(user, saved) {
  const modern = user.modern_default === true;
  const defaults = { layout: modern ? "modern" : "classic", palette: modern ? "jade" : "classic",
    mode: saved?.palette === "midnight" ? "dark" : "light", density: "standard" };
  for (const [key, options] of Object.entries(choices)) {
    if (options.includes(saved?.[key])) defaults[key] = saved[key];
  }
  return defaults;
}

const paths = {
  overview: "M3 3h7v8H3zM14 3h7v5h-7zM3 15h7v6H3zM14 12h7v9h-7z",
  review: "M3 14l3-10h12l3 10v6H3zM3 14h5l2 3h4l2-3h5",
  sources: "M3 7l9-4 9 4-9 4zM3 12l9 4 9-4M3 17l9 4 9-4",
  approved: "M5 4h15v17H5a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2ZM3 17h17M8 4v13M12 8h4",
  clients: "M2 21h20M4 21V4l11-2v19M15 8h5v13M8 7h3m-3 4h3m-3 4h3",
  members: "M13 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0ZM2 20v-2a5 5 0 0 1 5-4h4a5 5 0 0 1 5 4v2M17 5a3 3 0 0 1 0 6m1 3q4 1 4 6",
};

function decorateNavigation() {
  const nav = document.querySelector(".workspace-rail nav");
  for (const button of nav.querySelectorAll("[data-view]")) {
    const svg = document.createElementNS("http://www.w3.org/2000/svg", "svg");
    const path = document.createElementNS(svg.namespaceURI, "path");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("aria-hidden", "true");
    path.setAttribute("d", button.dataset.icon || paths[button.dataset.view] || paths.overview);
    svg.append(path);
    button.prepend(svg);
  }
  for (const [view, label] of [["overview", t("appearanceWorkspace")], ["approved", t("appearanceManage")]]) {
    const heading = document.createElement("span");
    heading.textContent = label;
    if (view === "overview") nav.prepend(heading);
    else nav.querySelector('[data-view="approved"]').after(heading);
  }
}

export function initAppearance($, onLayout) {
  const root = document.documentElement;
  const dark = window.matchMedia("(prefers-color-scheme: dark)");
  const theme = document.querySelector('meta[name="theme-color"]');
  const dialog = $("appearanceDialog");
  const inputs = dialog.querySelectorAll("input[type=radio]");
  let key, defaults, current;
  decorateNavigation();

  function paint() {
    const { layout, palette, mode, density } = current;
    const scheme = mode === "system" ? (dark.matches ? "dark" : "light") : mode;
    Object.assign(root.dataset, { layout, palette, mode, scheme, density });
    theme.content = getComputedStyle(root).getPropertyValue("--desk").trim();
    for (const input of inputs) input.checked = current[input.name] === input.value;
    onLayout(layout);
  }

  function persist(reset) {
    paint();
    try {
      if (key && reset) localStorage.removeItem(key);
      else if (key) localStorage.setItem(key, JSON.stringify(current));
      $("appearanceWarning").hidden = !!key;
    } catch {
      $("appearanceWarning").hidden = false;
    }
  }

  dark.addEventListener("change", () => {
    if (current?.mode === "system") paint();
  });
  $("appearanceOpen").onclick = () => dialog.showModal();
  $("appearanceDone").onclick = () => dialog.close();
  $("appearanceReset").onclick = () => {
    current = { ...defaults };
    persist(true);
  };
  dialog.onchange = ({ target: { name, value } }) => {
    if (!choices[name]?.includes(value)) return;
    current[name] = value;
    if (name === "palette" && value === "midnight") current.mode = "dark";
    persist(false);
  };

  return {
    enter(session) {
      key = appearanceKey(session);
      defaults = appearanceFor(session.user);
      $("workspaceName").textContent = session.workspace?.domain || t("sharedWorkspace");
      $("appearanceWarning").hidden = !!key;
      let saved;
      try {
        if (key) saved = JSON.parse(localStorage.getItem(key));
      } catch (error) {
        if (!(error instanceof SyntaxError)) $("appearanceWarning").hidden = false;
      }
      current = appearanceFor(session.user, saved);
      paint();
    },
    clear() {
      dialog.close();
      key = defaults = current = null;
      for (const name of [...Object.keys(choices), "scheme"]) delete root.dataset[name];
      $("workspaceName").textContent = "";
      theme.content = getComputedStyle(root).getPropertyValue("--desk").trim();
    },
  };
}
