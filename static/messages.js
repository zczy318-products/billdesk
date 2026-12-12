import catalog from "./messages.json" with { type: "json" };
import serverMessages from "../resources/service.en.json" with { type: "json" };

// UI messages use [zh-CN, en]. Lookup tables keep the original ledger keys.
export const { messages, origins, invoiceTypes, aliyunRecord } = catalog;
export { serverMessages };
