"use strict";

const guide = document.getElementById("guide");
const memberInvite = document.documentElement.dataset?.flow === "member";
if (memberInvite) document.getElementById("address").textContent = location.origin;
const picker = document.getElementById("language");
const labels = new Map([...document.querySelectorAll("[data-en]")].map(node => [node, node.textContent]));
const messages = document.getElementById("messages").content;
const languageLabel = picker.getAttribute("aria-label");
function message(key) {
  const node = messages.querySelector(`[data-key="${key}"]`);
  return picker.value === "en" ? node.dataset.en : node.textContent;
}

function applyLanguage() {
  const english = picker.value === "en";
  document.documentElement.lang = picker.value;
  picker.setAttribute("aria-label", english ? "Language" : languageLabel);
  for (const [node, text] of labels) node.textContent = english ? node.dataset.en : text;
  showInvitation();
}
const statusMessage = document.getElementById("status");
const manual = document.getElementById("manual");
const input = document.getElementById("link");

function inviteLink() {
  if (memberInvite) {
    if (location.search || !/^#invite=[A-Za-z0-9_-]+$/.test(location.hash)) return "";
    return location.origin + "/" + location.hash;
  }
  const code = location.hash.slice(1);
  if (location.protocol !== "https:" || location.search || !/^[a-f0-9]{12}[0-9]{8}$/i.test(code)) return "";
  return location.origin + "#" + code;
}

function showInvitation() {
  const valid = Boolean(inviteLink());
  document.getElementById("handoff").hidden = !valid;
  guide.textContent = valid ? message("invite") : picker.value === "en" ? guide.dataset.en : labels.get(guide);
  statusMessage.textContent = "";
  manual.hidden = true;
  input.value = "";
}

document.getElementById("copy").onclick = async () => {
  const link = inviteLink();
  if (!link) return;
  try {
    await navigator.clipboard.writeText(link);
    if (link === inviteLink()) {
      statusMessage.textContent = message("copied");
    }
  } catch {
    if (link !== inviteLink()) return;
    input.value = link;
    manual.hidden = false;
    input.focus();
    input.select();
    statusMessage.textContent = message("manual");
  }
};
window.addEventListener("hashchange", showInvitation);
try {
  picker.value = localStorage.getItem("billdesk.locale") === "en" ? "en" : "zh-CN";
} catch {
  picker.value = "zh-CN";
}
picker.onchange = () => {
  try { localStorage.setItem("billdesk.locale", picker.value); } catch { /* Storage may be disabled. */ }
  applyLanguage();
};
applyLanguage();
