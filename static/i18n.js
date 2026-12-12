import { messages, invoiceTypes, origins, serverMessages } from "./messages.js";

const storageKey = "billdesk.locale";

export function readLocale() {
  try {
    return globalThis.window?.localStorage?.getItem(storageKey) === "en" ? "en" : "zh-CN";
  } catch {
    return "zh-CN";
  }
}

export const locale = readLocale();

// Numeric placeholders are substituted once, even when values contain braces.
// English endings use {0:s} or {0:y:ies} for singular and plural forms.
export function t(key, ...values) {
  const text = messages[key][locale === "en" ? 1 : 0];
  return text.replace(/\{(\d+)(?::(\w+))?(?::(\w+))?\}/g, (_, index, suffix, plural) => {
    if (!suffix) return values[index];
    if (Number(values[index]) === 1) return plural ? suffix : "";
    return plural || suffix;
  });
}

export function initLanguage(root) {
  root.documentElement.lang = locale;
  for (const node of root.querySelectorAll("[data-i18n]")) {
    node.textContent = t(node.dataset.i18n);
  }
  for (const name of ["aria-label", "placeholder", "alt"]) {
    const attr = `data-i18n-${name}`;
    for (const node of root.querySelectorAll(`[${attr}]`)) {
      node.setAttribute(name, t(node.getAttribute(attr)));
    }
  }
  const edited = new WeakSet();
  root.addEventListener?.("input", ({ target }) => {
    if (target.matches("input:not([type=search]), textarea, select:not([data-language])")) {
      edited.add(target);
    }
  });
  for (const picker of root.querySelectorAll("[data-language]")) {
    picker.value = locale;
    picker.onchange = () => {
      if (picker.value === locale) return;
      const unsaved = [...root.querySelectorAll("input, textarea, select")].some(field =>
        edited.has(field) && field.getClientRects().length &&
        (field.type === "checkbox" ? field.checked !== field.defaultChecked : field.value !== field.defaultValue));
      if (unsaved && !window.confirm(t("switchLanguageWarning"))) {
        picker.value = locale;
        return;
      }
      try {
        window.localStorage.setItem(storageKey, picker.value);
        // Module-level labels and the current route are restored together.
        window.location.reload();
      } catch {
        picker.value = locale;
        window.alert(t("storageBlocked"));
      }
    };
  }
}

// Map only known protocol values at their display sites. Arbitrary text is never scanned.
export function displayLabel(labels, value) {
  return locale === "en" && Object.hasOwn(labels, value) ? labels[value] : value;
}

const categories = Object.fromEntries([
  messages.officeSupplies, messages.shippingAndLogistics, messages.technicalServices,
  messages.travelAndTransport, messages.cloudServices, messages.other,
]);
export const categoryValues = Object.keys(categories);
export const invoiceKindValues = Object.keys(invoiceTypes);
export const categoryLabel = value => displayLabel(categories, value);
export const invoiceKindLabel = value => displayLabel(invoiceTypes, value);
export const originLabel = value => displayLabel(origins, value);
export const serverMessage = value => displayLabel(serverMessages, value);

// Only parse the service's own reason templates. Names and keywords are literal arguments.
const reasonTemplates = [
  ["classifiedBy", 1], ["suggestedBy", 1], ["suggestedByRule", 0],
  ["buyerAndSellerMatch"], ["buyerIdMatch"], ["sellerIdMatch"],
  ["buyerNameMatch"], ["sellerNameMatch"], ["oppositePartyMismatch"],
  ["taxIdMismatch"], ["keptSavedCompany"], ["keptSavedCompanyOverMatch"],
].map(([key, category]) => {
  const parts = messages[key][0].split(/\{\d+\}/).map(part => part.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  return { key, category, pattern: new RegExp(`^${parts.join("(.+?)")}$`) };
});

export function classificationReason(reason = "") {
  if (!reason || locale !== "en") return reason || "";
  return reason.split(messages.summarySeparator[0]).map(part => {
    for (const { key, category, pattern } of reasonTemplates) {
      const match = pattern.exec(part);
      if (!match) continue;
      const args = match.slice(1);
      if (category !== undefined) args[category] = categoryLabel(args[category]);
      return t(key, ...args);
    }
    return serverMessage(part);
  }).join(" ");
}
