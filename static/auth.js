import { locale, t } from "./i18n.js";
// Workspace authentication controller for initial setup, login, and invite activation.

export function parseInviteHash(hash = location.hash) {
  if (!hash.startsWith("#invite=")) return "";
  try {
    return decodeURIComponent(hash.slice(8)).trim();
  } catch {
    return "";
  }
}

export function initAuth({ $, element, api, post, onAuthenticated, onLogoutForInvite, onReturnWorkspace }) {
  let busy = false;
  let initialized = true;
  let activeInviteToken = "";
  let inspectSequence = 0;

  function clearFieldError(inputId, errId) {
    const input = $(inputId);
    const err = $(errId);
    if (input) input.removeAttribute("aria-invalid");
    if (err) err.textContent = "";
  }

  function clearFormFeedback(alertId, pairs) {
    const alert = $(alertId);
    alert.hidden = true;
    alert.replaceChildren();
    for (const [inputId, errId] of pairs) clearFieldError(inputId, errId);
  }

  function showFormErrors(alertId, issues, summaryText = "") {
    const alert = $(alertId);
    alert.replaceChildren();
    if (issues.length) {
      const title = element("strong", t("checkTheFollowingFields"));
      const list = element("ul");
      for (const issue of issues) {
        const input = $(issue.inputId);
        const err = $(issue.errId);
        if (input) input.setAttribute("aria-invalid", "true");
        if (err) err.textContent = issue.message;
        const li = element("li");
        const link = element("a", t("labeledValue", issue.label, issue.message));
        link.href = "#" + issue.inputId;
        link.onclick = (e) => {
          e.preventDefault();
          input?.focus();
        };
        li.append(link);
        list.append(li);
      }
      alert.append(title, list);
    } else if (summaryText) {
      alert.append(element("p", summaryText));
    }
    alert.hidden = false;
    alert.focus();
  }

  function bindClearOnInput(pairs) {
    for (const [inputId, errId] of pairs) {
      $(inputId)?.addEventListener("input", () => clearFieldError(inputId, errId));
    }
  }

  const setupPairs = [
    ["setupToken", "setupTokenErr"],
    ["setupEmail", "setupEmailErr"],
    ["setupPassword", "setupPasswordErr"],
    ["setupConfirm", "setupConfirmErr"],
  ];
  const loginPairs = [
    ["loginEmail", "loginEmailErr"],
    ["loginPassword", "loginPasswordErr"],
  ];
  const invitePairs = [
    ["invitePassword", "invitePasswordErr"],
    ["inviteConfirm", "inviteConfirmErr"],
  ];
  bindClearOnInput(setupPairs);
  bindClearOnInput(loginPairs);
  bindClearOnInput(invitePairs);

  function resetPasswordToggles() {
    document.querySelectorAll("[data-toggle-password]").forEach((btn) => {
      const target = $(btn.dataset.togglePassword);
      if (target) target.type = "password";
      btn.textContent = t("show");
      btn.setAttribute("aria-pressed", "false");
      btn.setAttribute("aria-label", t(btn.dataset.i18nAriaLabel));
    });
  }

  function wipeSensitiveInputs() {
    for (const id of ["setupToken", "setupPassword", "setupConfirm", "loginPassword", "invitePassword", "inviteConfirm"]) {
      const el = $(id);
      if (el) el.value = "";
    }
    resetPasswordToggles();
  }

  document.querySelectorAll("[data-toggle-password]").forEach((btn) => {
    btn.onclick = () => {
      const input = $(btn.dataset.togglePassword);
      if (!input) return;
      const reveal = input.type === "password";
      input.type = reveal ? "text" : "password";
      btn.textContent = reveal ? t("hide") : t("show");
      btn.setAttribute("aria-pressed", String(reveal));
      const label = t(btn.dataset.i18nAriaLabel);
      btn.setAttribute("aria-label", reveal ? label.replace(t("show"), t("hide")) : label);
    };
  });

  function showPanel(panelId, titleText) {
    $("appHeader").hidden = true;
    $("main").hidden = true;
    $("authView").hidden = false;
    $("authLoading").hidden = panelId !== "authLoading";
    $("setupPanel").hidden = panelId !== "setupPanel";
    $("loginPanel").hidden = panelId !== "loginPanel";
    $("invitePanel").hidden = panelId !== "invitePanel";
    if (titleText) document.title = t("pageTitle", titleText);
  }

  function showGate({ isInitialized = true, notice = "", focusHeading = true } = {}) {
    initialized = isInitialized;
    activeInviteToken = "";
    wipeSensitiveInputs();
    clearFormFeedback("setupAlert", setupPairs);
    clearFormFeedback("loginAlert", loginPairs);
    $("loginNotice").textContent = notice;
    $("loginNotice").hidden = !notice;
    if (initialized) {
      showPanel("loginPanel", t("signInToYourWorkspace"));
      if (focusHeading) $("loginEmail").focus({ preventScroll: true });
    } else {
      showPanel("setupPanel", t("setUpAdministrator"));
      if (focusHeading) $("setupToken").focus({ preventScroll: true });
    }
  }

  function validEmailShape(value) {
    return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value);
  }

  $("setupForm").onsubmit = async (e) => {
    e.preventDefault();
    if (busy) return;
    clearFormFeedback("setupAlert", setupPairs);
    const token = $("setupToken").value.trim();
    const email = $("setupEmail").value.trim();
    const password = $("setupPassword").value;
    const confirm = $("setupConfirm").value;
    const issues = [];

    if (!token) issues.push({ inputId: "setupToken", errId: "setupTokenErr", label: t("localSetupCode"), message: t("enterTheSetupCodeFromBootstrap") });
    if (!validEmailShape(email)) issues.push({ inputId: "setupEmail", errId: "setupEmailErr", label: t("workEmail"), message: t("enterAValidWorkEmailAddress") });
    if (password.length < 10 || password.length > 128 || !password.trim()) {
      issues.push({ inputId: "setupPassword", errId: "setupPasswordErr", label: t("setPassword"), message: t("passwordRequirements") });
    }
    if (confirm !== password) issues.push({ inputId: "setupConfirm", errId: "setupConfirmErr", label: t("confirmPassword"), message: t("passwordMismatch") });
    if (issues.length) {
      showFormErrors("setupAlert", issues);
      return;
    }

    busy = true;
    $("setupSubmit").disabled = true;
    try {
      const session = await post(
        "/api/auth/setup",
        { bootstrap_token: token, email, password },
        { skipAuthReset: true },
      );
      wipeSensitiveInputs();
      initialized = true;
      onAuthenticated(session, { fromInvite: false });
    } catch (err) {
      showFormErrors("setupAlert", [], err.message);
    } finally {
      busy = false;
      $("setupSubmit").disabled = false;
    }
  };

  $("loginForm").onsubmit = async (e) => {
    e.preventDefault();
    if (busy) return;
    clearFormFeedback("loginAlert", loginPairs);
    $("loginNotice").hidden = true;
    const email = $("loginEmail").value.trim();
    const password = $("loginPassword").value;
    const issues = [];

    if (!validEmailShape(email)) issues.push({ inputId: "loginEmail", errId: "loginEmailErr", label: t("workEmail"), message: t("enterAValidWorkEmailAddress") });
    if (!password) issues.push({ inputId: "loginPassword", errId: "loginPasswordErr", label: t("password"), message: t("enterYourPassword") });
    if (issues.length) {
      showFormErrors("loginAlert", issues);
      return;
    }

    busy = true;
    $("loginSubmit").disabled = true;
    try {
      const session = await post(
        "/api/auth/login",
        { email, password },
        { skipAuthReset: true },
      );
      wipeSensitiveInputs();
      onAuthenticated(session, { fromInvite: false });
    } catch (err) {
      $("loginPassword").value = "";
      showFormErrors("loginAlert", [], err.message);
    } finally {
      busy = false;
      $("loginSubmit").disabled = false;
    }
  };

  async function inspectInvite(token) {
    const seq = ++inspectSequence;
    activeInviteToken = token;
    wipeSensitiveInputs();
    clearFormFeedback("inviteAlert", invitePairs);
    $("inviteSignedInNote").hidden = true;
    $("inviteInvalid").hidden = true;
    $("inviteForm").hidden = true;
    $("inviteChecking").hidden = false;
    $("inviteSummary").textContent = t("checkYourInvitedEmailAddressAnd");
    showPanel("invitePanel", t("activateYourWorkspaceAccount"));

    try {
      const info = await post("/api/auth/invite/inspect", { token }, { skipAuthReset: true });
      if (seq !== inspectSequence) return;
      $("inviteChecking").hidden = true;
      const expires = new Date(info.expires_at).toLocaleString(locale, {
        month: "2-digit",
        day: "2-digit",
        hour: "2-digit",
        minute: "2-digit",
        hour12: false,
      });
      $("inviteSummary").textContent = t("inviteDetails", info.domain, expires);
      $("inviteEmail").value = info.email;
      $("inviteForm").hidden = false;
      $("invitePassword").focus({ preventScroll: true });
    } catch (err) {
      if (seq !== inspectSequence) return;
      $("inviteChecking").hidden = true;
      $("inviteInvalidText").textContent = err.message || t("invalidInvite");
      $("inviteInvalid").hidden = false;
      $("inviteInvalid").focus();
    }
  }

  async function openInvite(token, currentStatus) {
    initialized = Boolean(currentStatus?.initialized ?? initialized);
    activeInviteToken = token;
    if (currentStatus?.authenticated && currentStatus.user) {
      showPanel("invitePanel", t("activateYourWorkspaceAccount"));
      $("inviteChecking").hidden = true;
      $("inviteInvalid").hidden = true;
      $("inviteForm").hidden = true;
      clearFormFeedback("inviteAlert", invitePairs);
      $("inviteSignedInText").textContent = t("inviteSessionWarning", currentStatus.user.email);
      $("inviteSignedInNote").hidden = false;
      $("inviteReturnApp").focus({ preventScroll: true });
      return;
    }
    await inspectInvite(token);
  }

  $("inviteReturnApp").onclick = () => {
    activeInviteToken = "";
    onReturnWorkspace();
  };

  $("inviteSwitchAccount").onclick = async () => {
    const token = activeInviteToken;
    if (!(await onLogoutForInvite())) return;
    if (token) await inspectInvite(token);
  };

  function returnToDefaultGate() {
    activeInviteToken = "";
    if (parseInviteHash()) history.replaceState(null, "", location.pathname + location.search);
    showGate({ isInitialized: initialized });
  }

  $("inviteBackLogin").onclick = returnToDefaultGate;
  $("inviteToLogin").onclick = returnToDefaultGate;

  $("inviteForm").onsubmit = async (e) => {
    e.preventDefault();
    if (busy || !activeInviteToken) return;
    clearFormFeedback("inviteAlert", invitePairs);
    const password = $("invitePassword").value;
    const confirm = $("inviteConfirm").value;
    const issues = [];

    if (password.length < 10 || password.length > 128 || !password.trim()) {
      issues.push({ inputId: "invitePassword", errId: "invitePasswordErr", label: t("setPassword"), message: t("passwordRequirements") });
    }
    if (confirm !== password) issues.push({ inputId: "inviteConfirm", errId: "inviteConfirmErr", label: t("confirmPassword"), message: t("passwordMismatch") });
    if (issues.length) {
      showFormErrors("inviteAlert", issues);
      return;
    }

    busy = true;
    $("inviteSubmit").disabled = true;
    try {
      const session = await post(
        "/api/auth/invite/activate",
        { token: activeInviteToken, password },
        { skipAuthReset: true },
      );
      activeInviteToken = "";
      wipeSensitiveInputs();
      initialized = true;
      onAuthenticated(session, { fromInvite: true });
    } catch (err) {
      showFormErrors("inviteAlert", [], err.message);
    } finally {
      busy = false;
      $("inviteSubmit").disabled = false;
    }
  };

  function showLoading() {
    showPanel("authLoading", t("checkingSignIn"));
  }

  return {
    showLoading,
    showGate,
    openInvite,
    setInitialized(value) {
      initialized = Boolean(value);
    },
  };
}
