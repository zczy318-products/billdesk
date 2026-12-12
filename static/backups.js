import { locale, t } from "./i18n.js";
const path = '/api/admin/backups';
const kinds = { manual: t("manual"), auto: t("automatic"), rollback: t("beforeRestore") };

export function initBackups({ $, api, post }) {
  const rows = $('backupRows');
  const status = $('backupStatus');
  let generation = 0;
  let busy = false;
  function disable(value) {
    busy = value;
    $('ledgerBackups').querySelectorAll('button').forEach(button => button.disabled = value);
  }
  function row(item) {
    const label = `${new Date(item.created).toLocaleString(locale)} · ${kinds[item.kind]}`;
    const line = document.createElement('tr');
    const button = document.createElement('button');
    button.textContent = t("restore");
    button.onclick = () => {
      if (busy || !window.confirm(t("restoreTheLedgerFromNthisOverwrites", label))) return;
      run(async () => {
        await post(`${path}/${encodeURIComponent(item.id)}/restore`, { confirm: true, backup_id: item.id });
        window.location.reload();
      });
    };
    for (const value of [label, `${Math.ceil(item.size / 1024)} KB`, button]) {
      const cell = document.createElement('td');
      cell.append(value);
      line.append(cell);
    }
    return line;
  }
  async function run(action) {
    if (busy) return;
    const current = generation;
    disable(true);
    status.textContent = action ? t("workingKeepTheWorkspaceOpen") : t("loadingBackups");
    try {
      if (action) await action();
      if (current !== generation) return;
      const data = await api(path);
      if (current !== generation) return;
      rows.replaceChildren(...data.backups.map(row));
      status.textContent = data.auto_failed ? t("automaticBackupIncompleteCheckAvailableSpace") :
        !data.backups.length ? t("noBackupsYet") : action ? t("done") : '';
    } catch (error) {
      if (current === generation) status.textContent = error.message;
    } finally {
      if (current === generation) disable(false);
    }
  }
  $('createBackup').onclick = () => run(() => post(path, {}));
  $('reloadBackups').onclick = () => run();
  return { setActive(active) {
    generation++;
    rows.replaceChildren();
    status.textContent = '';
    disable(false);
    if (active) run();
  } };
}
