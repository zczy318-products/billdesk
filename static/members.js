import { locale, t } from "./i18n.js";
// Admin member management, per-member entity scope and one-time corporate email invite draft controller.

function formatStamp(iso) {
  if (!iso) return "—";
  const date = new Date(iso);
  if (Number.isNaN(date.getTime())) return iso;
  return date.toLocaleString(locale, {
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hour12: false,
  });
}

function buildInviteDraft(invite) {
  const expiry = formatStamp(invite.expires_at);
  const subject = t("youReInvitedToBilldesk");
  const body = [
    t("hello"),
    "",
    t("openTheLinkBelowToJoin", invite.email),
    invite.invite_url,
    "",
    t("thisSingleUseLinkExpires", expiry),
  ].join("\r\n");
  const [local, domain] = invite.email.split("@");
  const recipient = `${encodeURIComponent(local)}@${domain}`;
  const url = `mailto:${recipient}?subject=${encodeURIComponent(subject)}&body=${encodeURIComponent(body)}`;
  return { expiry, body, url };
}

export function scopeSummary(scope) {
  if (!scope || scope.mode !== "limited") return t("scopeAll");
  const count = Array.isArray(scope.client_ids) ? scope.client_ids.length : 0;
  const parts = [count ? t("selectedCompanyCount", count) : t("noCompaniesSelected")];
  if (scope.include_unassigned) parts.push(t("includingUnassignedInvoices"));
  return parts.join(t("comma"));
}

export function scopeEntityOptions(clients, chosenIds) {
  const chosen = new Set((chosenIds || []).map(Number));
  const list = Array.isArray(clients) ? clients : [];
  return [...list]
    .sort((a, b) => Number(a.active === false) - Number(b.active === false) || a.id - b.id)
    .map((client) => ({
      id: client.id,
      label: (client.name || t("companyById", client.id)) + (client.active === false ? t("disabledSuffix") : ""),
      inactive: client.active === false,
      checked: chosen.has(Number(client.id)),
    }));
}

export function scopePayload(mode, clientIds, includeUnassigned) {
  if (mode !== "limited") return { mode: "all", client_ids: [], include_unassigned: false };
  const ids = [...new Set((clientIds || []).map(Number))].filter((id) => Number.isInteger(id) && id > 0);
  ids.sort((a, b) => a - b);
  return { mode: "limited", client_ids: ids, include_unassigned: Boolean(includeUnassigned) };
}

export function initMembers({ $, element, api, post, toast, currentUser }) {
  let active = false;
  let busy = false;
  let loading = false;
  let createSeq = 0;
  let lastInvite = null;
  let workspaceInfo = null;
  let users = [];
  let entities = [];
  let scopeDraft = null;

  const statusLabels = {
    pending: t("pendingActivation"),
    used: t("activated"),
    expired: t("expired"),
    revoked: t("revoked"),
  };

  function setBusy(value) {
    busy = Boolean(value);
    $("createInviteBtn").disabled = busy;
    document.querySelectorAll("#membersRows button, #invitesRows button, #membersRows input").forEach((btn) => {
      btn.disabled = busy;
    });
  }

  function clearInviteErrors() {
    $("createInviteAlert").hidden = true;
    $("createInviteAlert").replaceChildren();
    $("newInviteEmail").removeAttribute("aria-invalid");
    $("newInviteEmailErr").textContent = "";
  }

  function clearGeneratedInvite() {
    lastInvite = null;
    $("generatedInvite").hidden = true;
    $("generatedInviteExpiry").textContent = "";
    $("generatedOriginNote").textContent = "";
    $("generatedInviteUrl").value = "";
    $("generatedInviteStatus").textContent = "";
    $("openInviteMailto").removeAttribute("href");
  }

  function showInviteError(inputId, errId, message) {
    const alert = $("createInviteAlert");
    alert.replaceChildren();
    if (inputId && errId) {
      $(inputId).setAttribute("aria-invalid", "true");
      $(errId).textContent = message;
      const link = element("a", message);
      link.href = "#" + inputId;
      link.onclick = (e) => {
        e.preventDefault();
        $(inputId).focus();
      };
      alert.append(link);
    } else {
      alert.append(element("p", message));
    }
    alert.hidden = false;
    alert.focus();
  }

  $("newInviteEmail").addEventListener("input", () => {
    $("newInviteEmail").removeAttribute("aria-invalid");
    $("newInviteEmailErr").textContent = "";
  });

  function openScope(user) {
    if (busy) return;
    const scope = user.client_scope || { mode: "all", client_ids: [], include_unassigned: false };
    scopeDraft = scopeDraft?.userId === user.id ? null : {
      userId: user.id,
      mode: scope.mode === "limited" ? "limited" : "all",
      ids: new Set((scope.client_ids || []).map(Number)),
      include: Boolean(scope.include_unassigned),
    };
    renderUsers();
  }

  function scopeEditor(user) {
    const draft = scopeDraft;
    const box = element("div");
    box.className = "scope-editor";
    const modes = element("fieldset");
    modes.append(element("legend", t("companyAccess")));
    const list = element("div");
    const grid = element("div");
    grid.className = "scope-entities";
    const pick = (mode, text) => {
      const label = element("label");
      label.className = "checkline";
      const input = element("input");
      input.type = "radio";
      input.name = "scopeMode" + user.id;
      input.value = mode;
      input.checked = draft.mode === mode;
      input.disabled = busy;
      input.onchange = () => {
        draft.mode = mode;
        list.hidden = mode !== "limited";
      };
      label.append(input, " " + text);
      return label;
    };
    modes.append(pick("all", t("scopeAll")), pick("limited", t("selectedCompanies")));
    list.hidden = draft.mode !== "limited";
    const options = scopeEntityOptions(entities, [...draft.ids]);
    if (!options.length) {
      const none = element("p", t("noCompaniesSetUpYetAdd"));
      none.className = "meta";
      grid.append(none);
    }
    for (const option of options) {
      const label = element("label");
      label.className = "checkline" + (option.inactive ? " is-inactive" : "");
      const input = element("input");
      input.type = "checkbox";
      input.checked = option.checked;
      input.disabled = busy;
      input.onchange = () => {
        if (input.checked) draft.ids.add(Number(option.id));
        else draft.ids.delete(Number(option.id));
      };
      label.append(input, " " + option.label);
      grid.append(label);
    }
    const unassigned = element("label");
    unassigned.className = "checkline";
    const include = element("input");
    include.type = "checkbox";
    include.checked = draft.include;
    include.disabled = busy;
    include.onchange = () => { draft.include = include.checked; };
    unassigned.append(include, t("allowAccessToUnassignedInvoices"));
    list.append(grid, unassigned);
    const note = element("p", t("thisMemberCanOnlyViewAnd"));
    note.className = "field-hint";
    const actions = element("div");
    actions.className = "scope-actions";
    const save = element("button", t("save"));
    save.type = "button";
    save.className = "primary";
    save.disabled = busy;
    save.onclick = () => saveScope(user);
    const cancel = element("button", t("cancel"));
    cancel.type = "button";
    cancel.className = "link";
    cancel.disabled = busy;
    cancel.onclick = () => { scopeDraft = null; renderUsers(); };
    actions.append(save, cancel);
    box.append(modes, list, note, actions);
    return box;
  }

  async function saveScope(user) {
    if (busy || scopeDraft?.userId !== user.id) return;
    const body = scopePayload(scopeDraft.mode, [...scopeDraft.ids], scopeDraft.include);
    setBusy(true);
    $("membersMsg").textContent = "";
    try {
      await api("/api/admin/users/" + user.id + "/scope", {
        method: "PUT",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify(body),
      });
      if (!active || !currentUser()) return;
      scopeDraft = null;
      toast(t("updatedCompanyAccessFor", user.email, scopeSummary(body)));
      await load();
    } catch (err) {
      if (active) $("membersMsg").textContent = err.message;
    } finally {
      setBusy(false);
    }
  }

  function renderUsers(next) {
    if (next) users = next;
    const me = currentUser()?.id;
    $("membersCount").textContent = t("member", users.length);
    $("membersEmpty").hidden = users.length > 0;
    const frag = document.createDocumentFragment();
    for (const user of users) {
      const tr = element("tr");
      const identity = element("td");
      identity.append(element("strong", user.email));

      const roleCell = element("td");
      const roleBadge = element("span", user.role === "admin" ? t("administrator") : t("regularMember"));
      roleBadge.className = "role-badge" + (user.role === "admin" ? " is-admin" : "");
      roleCell.append(roleBadge);

      const statusCell = element("td");
      const statusMark = element("span", user.active ? t("active") : t("disabled"));
      statusMark.className = "status" + (user.active ? " approved" : "");
      statusCell.append(statusMark);

      const scopeCell = element("td");
      if (user.role === "admin") {
        const all = element("span", t("scopeAll"));
        all.className = "meta";
        scopeCell.append(all);
      } else {
        scopeCell.append(element("span", scopeSummary(user.client_scope) + " "));
        const edit = element("button", scopeDraft?.userId === user.id ? t("collapse") : t("configure"));
        edit.type = "button";
        edit.className = "link";
        edit.disabled = busy;
        edit.setAttribute("aria-label", t("setCompanyAccessFor", user.email));
        edit.setAttribute("aria-expanded", String(scopeDraft?.userId === user.id));
        edit.onclick = () => openScope(user);
        scopeCell.append(edit);
      }

      const loginCell = element("td", user.last_login_at ? formatStamp(user.last_login_at) : t("neverSignedIn"));
      loginCell.className = "tabular-cell";

      const actionCell = element("td");
      if (user.id === me) {
        const selfNote = element("span", t("yourAccount"));
        selfNote.className = "meta";
        actionCell.append(selfNote);
      } else if (user.active) {
        const deactivateBtn = element("button", t("disable"));
        deactivateBtn.type = "button";
        deactivateBtn.className = "link bad";
        deactivateBtn.disabled = busy;
        deactivateBtn.setAttribute("aria-label", t("disableMember", user.email));
        deactivateBtn.onclick = () => deactivateUser(user);
        actionCell.append(deactivateBtn);
      } else {
        actionCell.append(element("span", "—"));
      }

      tr.append(identity, roleCell, statusCell, scopeCell, loginCell, actionCell);
      frag.append(tr);
      if (scopeDraft?.userId === user.id && user.role !== "admin") {
        const editorRow = element("tr");
        editorRow.className = "scope-row";
        const cell = element("td");
        cell.colSpan = 6;
        cell.append(scopeEditor(user));
        editorRow.append(cell);
        frag.append(editorRow);
      }
    }
    $("membersRows").replaceChildren(frag);
  }

  function renderInvites(invites) {
    $("invitesCount").textContent = t("invitation", invites.length);
    $("invitesEmpty").hidden = invites.length > 0;
    const frag = document.createDocumentFragment();
    for (const inv of invites) {
      const tr = element("tr");
      const identity = element("td");
      identity.append(element("strong", inv.email));

      const statusCell = element("td");
      const mark = element("span", statusLabels[inv.status] || inv.status);
      mark.className = "status" + (inv.status === "used" ? " approved" : "");
      statusCell.append(mark);

      const expiryCell = element("td", formatStamp(inv.expires_at));
      expiryCell.className = "tabular-cell";

      const actionCell = element("td");
      if (inv.status === "pending") {
        const revokeBtn = element("button", t("revoke"));
        revokeBtn.type = "button";
        revokeBtn.className = "link bad";
        revokeBtn.disabled = busy;
        revokeBtn.setAttribute("aria-label", t("revokeInvitationFor", inv.email));
        revokeBtn.onclick = () => revokeInvite(inv);
        actionCell.append(revokeBtn);
      } else {
        actionCell.append(element("span", inv.used_at ? t("used") : "—"));
      }

      tr.append(identity, statusCell, expiryCell, actionCell);
      frag.append(tr);
    }
    $("invitesRows").replaceChildren(frag);
  }

  async function load() {
    if (!active || loading) return;
    loading = true;
    try {
      const [data, catalog] = await Promise.all([
        api("/api/admin/members"),
        api("/api/clients?all=1").catch(() => ({ clients: [] })),
      ]);
      if (!active || !currentUser()) return;
      workspaceInfo = data.workspace;
      entities = Array.isArray(catalog.clients) ? catalog.clients : [];
      $("membersDomainNote").textContent = data.workspace.configured_web_origin
        ? t("colleaguesCanAccessTheWorkspaceAt", data.workspace.web_origin)
        : t("thisInvitationUsesTheLocalAddress", data.workspace.web_origin);
      $("newInviteEmailHint").textContent = t("inviteColleaguesAtSendingANew", data.workspace.domain);
      $("membersMsg").textContent = "";
      renderUsers(data.users);
      renderInvites(data.invites);
    } catch (err) {
      if (active) $("membersMsg").textContent = err.message;
    } finally {
      loading = false;
    }
  }

  async function deactivateUser(user) {
    if (busy) return;
    if (!confirm(t("disableNthisWillImmediatelyEndAll", user.email))) return;
    setBusy(true);
    $("membersMsg").textContent = "";
    try {
      await api("/api/admin/users/" + user.id, {
        method: "PATCH",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ active: false }),
      });
      if (!active || !currentUser()) return;
      toast(t("disabledAndEndedAllActiveSessions", user.email));
      await load();
    } catch (err) {
      if (active) $("membersMsg").textContent = err.message;
    } finally {
      setBusy(false);
    }
  }

  async function revokeInvite(inv) {
    if (busy) return;
    if (!confirm(t("revokeThePendingInvitationFor", inv.email))) return;
    setBusy(true);
    $("membersMsg").textContent = "";
    try {
      await api("/api/admin/invites/" + inv.id, { method: "DELETE" });
      if (!active || !currentUser()) return;
      if (lastInvite?.email === inv.email) clearGeneratedInvite();
      toast(t("revokedTheInvitationFor", inv.email));
      await load();
    } catch (err) {
      if (active) $("membersMsg").textContent = err.message;
    } finally {
      setBusy(false);
    }
  }

  $("createInviteForm").onsubmit = async (e) => {
    e.preventDefault();
    if (busy || !active || !currentUser()) return;
    clearInviteErrors();
    const input = $("newInviteEmail");
    const email = input.value.trim().toLowerCase();

    if (!input.validity.valid) {
      showInviteError("newInviteEmail", "newInviteEmailErr", t("enterAValidWorkEmailAddress"));
      return;
    }
    if (workspaceInfo?.domain && !email.endsWith("@" + workspaceInfo.domain)) {
      showInviteError("newInviteEmail", "newInviteEmailErr", t("onlyAddressesCanBeInvited", workspaceInfo.domain));
      return;
    }

    const seq = ++createSeq;
    setBusy(true);
    clearGeneratedInvite();
    try {
      const created = await post("/api/admin/invites", { email });
      if (seq !== createSeq || !active || !currentUser()) return;

      const draft = buildInviteDraft(created);
      lastInvite = { ...created, body: draft.body };
      $("generatedInviteExpiry").textContent = t("expiryTime", draft.expiry);
      $("generatedOriginNote").textContent = t("selectYourWorkAccountInYour", created.email);
      $("generatedInviteUrl").value = created.invite_url;
      $("openInviteMailto").href = draft.url;
      $("generatedInviteStatus").textContent = t("ifTheDraftDidnTOpen");
      $("generatedInvite").hidden = false;
      $("newInviteEmail").value = "";
      $("openInviteMailto").focus({ preventScroll: true });
      $("openInviteMailto").click();
      await load();
    } catch (err) {
      if (seq === createSeq && active && currentUser()) {
        showInviteError(null, null, err.message);
      }
    } finally {
      if (seq === createSeq) setBusy(false);
    }
  };

  async function copyText(text, successMsg) {
    try {
      await navigator.clipboard.writeText(text);
      $("generatedInviteStatus").textContent = successMsg;
    } catch {
      $("generatedInviteUrl").focus();
      $("generatedInviteUrl").select();
      $("generatedInviteStatus").textContent = t("clipboardAccessBlockedCopyTheLink");
    }
  }

  $("copyInviteUrl").onclick = () => {
    if (!lastInvite) return;
    copyText(lastInvite.invite_url, t("invitationLinkCopied"));
  };

  $("copyInviteEmail").onclick = () => {
    if (!lastInvite) return;
    copyText(lastInvite.body, t("emailBodyCopiedPasteItInto"));
  };

  $("closeGeneratedInvite").onclick = clearGeneratedInvite;

  return {
    setActive(value) {
      const next = Boolean(value);
      if (active === next) return;
      active = next;
      if (active) {
        load();
      } else {
        createSeq++;
        setBusy(false);
      }
    },
    clear() {
      active = false;
      createSeq++;
      workspaceInfo = null;
      setBusy(false);
      clearInviteErrors();
      clearGeneratedInvite();
      $("membersMsg").textContent = "";
      users = [];
      entities = [];
      scopeDraft = null;
      $("membersRows").replaceChildren();
      $("invitesRows").replaceChildren();
    },
  };
}
