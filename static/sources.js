import { aliyunRecord } from "./messages.js";
import { t } from "./i18n.js";
import { initAliyun } from "./aliyun.js?v=20261212-languages";
import { initIntake } from "./intake.js?v=20261212-languages";
import { initMail } from "./mail.js?v=20261213-invoice-links";

export function initSources(services, { chooseFiles, connectPhone }) {
  const { $, element } = services;
  const sources = [
    {
      key: "aliyun", group: t("onlineServices"), name: t("alibabaCloud"), action: t("viewInvoices"),
      description: t("selectIssuedInvoicesFromTheBilling"),
      panel: "aliyunPanel", init: initAliyun, recordSource: aliyunRecord,
    },
    {
      key: "mail", group: t("onlineServices"), name: t("emailIntake"), action: t("viewMailbox"),
      description: t("fetchInvoiceAttachmentsFromYourFinance"),
      panel: "mailPanel", init: initMail,
    },
    {
      key: "intake", group: t("filesAndDevices"), name: t("intakeFolder"), action: t("viewFolder"),
      description: t("selectPdfZipXmlOrOfd"),
      panel: "intakePanel", init: initIntake,
    },
    {
      key: "upload", group: t("filesAndDevices"), name: t("localFiles"), action: t("chooseFiles"),
      description: t("selectMultiplePdfsImagesXmlOr"), run: chooseFiles,
    },
    {
      key: "phone", group: t("filesAndDevices"), name: t("phoneCamera"), action: t("pairPhone"),
      description: t("takePhotosInBilldeskAndSync"), run: connectPhone,
    },
  ];
  const groups = new Map();
  const pages = new Map();
  const controllers = [];
  let phoneEntry = null;
  for (const source of sources) {
    if (!groups.has(source.group)) {
      const section = element("section");
      section.className = "source-group";
      const list = element("ul");
      section.append(element("h2", source.group), list);
      $("sourceDirectory").append(section);
      groups.set(source.group, list);
    }
    const row = element(source.panel ? "a" : "button");
    row.className = "source-entry";
    row.id = "source-" + source.key;
    if (source.panel) {
      const route = "sources/" + source.key;
      row.href = "#" + route;
      const controller = source.init(services);
      controllers.push(controller);
      pages.set(route, {
        name: source.name, panel: $(source.panel), controller, recordSource: source.recordSource,
      });
    } else {
      row.type = "button";
      row.onclick = source.run;
    }
    const description = element("span", source.description);
    description.className = "source-description";
    const action = element("span", source.action);
    action.className = "source-action";
    const arrow = element("span", "→");
    arrow.setAttribute("aria-hidden", "true");
    action.append(arrow);
    row.append(element("strong", source.name), description, action);
    const item = element("li");
    item.append(row);
    if (source.key === "phone") phoneEntry = item;
    groups.get(source.group).append(item);
  }
  return {
    pages,
    setAdmin(isAdmin) {
      // Device pairing is restricted to workspace administrators.
      if (phoneEntry) phoneEntry.hidden = !isAdmin;
      for (const controller of controllers) controller.setAdmin?.(isAdmin);
    },
  };
}
