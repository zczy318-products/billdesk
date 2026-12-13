# 青账（Billdesk）

[English](README.md) · **简体中文** · [Español](README.es.md) · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · [Français](README.fr.md) · [Deutsch](README.de.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

青账是一款以本地存储为主的发票工作台。你可以在 Flutter 桌面端导入发票和收据，分类、复核、关联原件，再导出台账。账本服务把原件、识别字段和复核记录保存在运行服务的电脑上，使用 SQLite 存储。手机配对后，拍下的票据可以直接进入同一本账。

![青账工作台按公司和费用类别汇总本月金额，并展示近六个月的趋势](docs/screenshots/overview-zh-CN.png)

*桌面端支持简体中文和英文。截图均使用虚构数据。*

<details>
<summary>查看收件箱和发票复核界面</summary>

![收件箱中有两张刚导入的单据等待复核](docs/screenshots/inbox-zh-CN.png)

![左侧显示发票原件，右侧可核对识别出的字段](docs/screenshots/review-zh-CN.png)

</details>

**社区源码预览版 [v0.5.0](CHANGELOG.md)** 对应[构建号 11](mobile/pubspec.yaml)，采用 [Apache 2.0 许可证](LICENSE)。本版仅提供源码。首次试用建议使用项目自带的虚构票据。

- 想在本机试用，可以先[从源码启动账本服务](#从源码启动账本服务)，再按 [macOS 构建与打包](#macos-构建与打包)和[桌面版快速上手](docs/quickstart.zh-CN.md)操作。
- 想让同事共用一本账，请先[配置办公室共享账本](#配置办公室共享账本)。用手机拍票请看[手机配对](#手机配对)。
- 接入外部服务或共享账本前，请阅读[数据与隐私](PRIVACY.md)。发现安全问题请按[安全报告指南](SECURITY.md)私下反馈。参与开发请看[贡献指南](CONTRIBUTING.md)。

## 桌面设置与界面语言

点击右上角的齿轮打开「设置」。macOS 快捷键为 `⌘ + ,`，Windows 和 Linux 为 `Ctrl + ,`。在「通用设置」中可选择简体中文或 English。桌面登录页和手机收件箱也可以通过地球图标切换语言。

登录后，在桌面端打开「设置 → 外观」，或点击网页工作台右上角的调色板。你可以选择经典顶栏或现代侧栏，搭配经典、青瓷、靛蓝、墨夜四种配色，并调整明暗模式和信息密度。选择后立即生效，桌面端和浏览器分别按账号保存在本机。新账号默认使用现代侧栏和青瓷，已有账号沿用经典界面及原来的明暗模式。「恢复默认外观」会恢复该账号的初始设置。

在「服务连接」中，可以先测试本地或办公室的账本地址，再切换连接。「关于青账」显示版本、更新通道和许可证，未配置在线更新源的本地构建也会显示通道状态。管理员还可管理「数据与备份」「设备与同步」「识别与 AI」「收票邮箱」和「第三方集成」。Odoo 凭据来自服务进程的环境变量。设置页只在本地检查配置，不会连接 Odoo。

邀请引导页、手机配对页和可选的网页工作台都有语言菜单。各应用和浏览器中的各个站点分别保存语言偏好。网页工作台切换语言时会刷新页面，请先保存编辑内容。

语言设置影响界面文字和支持翻译的服务提示。票据原件、识别文本、公司名称、已保存的分类值和电子表格格式保持原样。

## 数据与备份

从源码运行时，服务默认使用 `data/`。打包后的桌面应用默认使用系统应用支持目录下的 `billdesk-workspace`，设置 `BILLDESK_DATA` 可指定其他位置。即使关闭办公室共享，服务仍会在本机回环地址和选定的网络地址上为手机单独监听 HTTPS 端口。

桌面端的文字识别（OCR）在账本服务所在的电脑上运行。启用并使用「AI 补全」时，服务会把识别出的票面文本发送给配置的模型服务商。**AI 密钥和邮箱密码以明文保存在本地 `data/*.secret` 文件中**，POSIX 权限为 `0600`。请限制对服务账号和相关文件的访问。

管理员可在「设置 → 数据与备份」中创建加密的 SQLite 快照，并选择性恢复账本表。快照不含单独存放的凭据文件。复制整个数据目录时，数据库、明文凭据和备份密钥可能会被一起复制。详见[备份与恢复范围](PRIVACY.md#backup-and-recovery-boundaries)。

## 导入和复核发票

将 PDF、照片或发票 XML 导入收件箱。服务直接读取 PDF 内嵌文字和支持的 XML，对扫描件使用本地 OCR。可识别中国大陆增值税电子发票、英文商业发票，以及符合 Peppol BIS Billing 3 的 UBL 发票和贷项通知单。Peppol 支持范围为文件导入。OFD 和未识别的 XML 原件也会保留，供人工复核。

确认费用前，请核对发票总额、币种和开票日期。已付金额和余额单独记录。日期或币种有歧义时需要人工确认。报价单、形式发票和贷项通知单单独处理，不计入普通费用。同一发票的 PDF 和 XML 共用一条记录，原件之间有冲突时会提示复核。台账按币种分别汇总，导出时每行都带有币种。目前 Odoo 供应商账单草稿仅支持人民币（CNY）。

### 客户归属与分类

管理员可以在共享工作台维护客户公司。导入或拍照前可先指定客户，也可直接导入。青账将购销双方与客户名录比对。购方匹配表示采购，销方匹配表示销售。多个主体同时匹配，或识别结果与预选客户不一致时，复核人可查看原因并手动确定归属。

每张票据有一个归属主体、一个业务方向、单据类型和费用类别，还可添加多个项目标签。标签用于分组，金额仍按单张票据计算一次。复核时，可以把客户、供应商和品名关键词组合成规则。后续票据匹配时，系统会建议使用更正后的类别和标签。收件箱和已复核台账支持按这些条件筛选，已复核的结果可导出为 CSV 或 Excel。

客户标签用于同一工作台内的分类。工作台通过成员身份和设备配对控制访问，管理员可在「成员管理」中限定每位成员能处理的公司主体。对已分类的票据，Odoo 连接器仅接受归属于已配置 Odoo 公司的采购单据。

## 仓库结构

- [账本服务](serve.py)提供 Flutter 各端共用的本地 API。`resources/` 包含翻译、手机配对页和成员邀请引导页。可按需启用[兼容版网页工作台](static/)。
- [阿里云页面脚本](browser/aliyun/)从已连接的浏览器读取发票列表、详情和 PDF。
- [Flutter 应用](mobile/)包含 macOS、Windows、Linux 桌面工作台和 Android、iOS 手机客户端。两端共用的示例票据位于 `mobile/assets/samples/`。
- [桌面打包脚本](scripts/package_desktop.py)负责将后端放入安装目录。[macOS 验收脚本](scripts/verify_macos_app.py)用临时数据测试打包后的应用。

源码归档时请排除本地账本 `data/`、下载的 OCR 模型 `models/` 和打包产物 `releases/`。

## 许可证

青账采用 [Apache License 2.0](LICENSE)。随附的 Barlow Condensed 字体采用 [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt)。分发应用前，请参照[第三方声明](THIRD_PARTY_NOTICES.md)核对依赖、原生库和模型的许可条件。

## Flutter 桌面工作台

`mobile/` 中的 Flutter 应用在 macOS、Windows 和 Linux 上打开桌面工作台，在 iOS 和 Android 上打开手机收件箱。

- **身份验证**。桌面端使用成员会话（`/api/auth/*`、`billdesk_session`），配对手机使用独立的设备令牌。
- **服务启停**。启动时，桌面端先探测工作台地址，默认为 `http://127.0.0.1:8876`。可以通过 `BILLDESK_DESKTOP_URL` 或应用内的连接设置修改。发现已有服务时会直接复用，退出应用后该服务继续运行。如果目标为本机回环地址且没有服务，应用会从内置 `backend/` 目录（开发时为仓库根目录）启动 `serve.py`，退出时只关闭自己启动的子进程。
- **本地交付**。本地桌面包默认未配置在线更新源。可用 `scripts/rehearse_local_update.py`、一次性测试密钥对和本地更新源演练签名更新。脚本要求起始应用版本为 `0.4.1`。

### 运行模式

| 安装方式 | 启动方法 | 浏览器打开工作台地址时的内容 |
| --- | --- | --- |
| 独立桌面版 | 打开青账，应用自动启动内置服务，首次运行时读取初始化码。 | 桌面端连接说明和成员邀请链接复制按钮 |
| 已有办公室或本地服务 | 单独运行 `serve.py`，再从桌面端连接。 | 安装了网页资源时显示兼容版工作台，设置 `BILLDESK_LEGACY_WEB=0` 时显示邀请引导页。 |
| 兼容浏览器的桌面版 | 打包时给 `scripts/package_desktop.py` 加上 `--legacy-web`。 | 兼容版工作台，支持浏览器登录和激活。 |

仍需要浏览器的团队可以选择兼容版。默认桌面包省略 `static/`。要重新启用网页工作台，请使用包含这些文件的构建，并从运行 `serve.py` 的进程环境中移除 `BILLDESK_LEGACY_WEB=0`。桌面端复用已有服务时保留其配置。切换模式请继续使用同一个账本数据目录。

切换模式后，本地 API、办公室 HTTPS 监听、权限和手机独立监听均保持可用，手机相机仍可打开配对页。开发时可设置 `BILLDESK_AUTOSTART=0`，让桌面端只连接已有服务。

新工作流程优先在 Flutter 中开发。过渡期内，网页工作台继续接收兼容性和安全修复。桌面端支持核对购销双方信息、税号、单据类型、小计、已付金额、余额和六种费用类别。批量复核支持逐张确认公司，并使用统一的发票类型列表。桌面文件选择器支持多选。停用网页工作台前，还需核对浏览器拖放和同页浏览多份原件的体验。

### macOS 构建与打包

在 Apple 芯片的 Mac 上，先按[从源码启动账本服务](#从源码启动账本服务)中的步骤创建 `.venv` 并下载模型。安装 Flutter、Xcode、`uv` 和可独立迁移的 Python 3.11（`uv python install 3.11 --python-preference only-managed`）。从仓库根目录运行下列命令，确保目标路径 `releases/macos/Billdesk.app` 尚未被占用。对外分发前请先[核查原生库和模型](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview)。

```sh
cd mobile
flutter pub get
flutter build macos --release
cd ..
mkdir -p releases/macos
cp -a mobile/build/macos/Build/Products/Release/Billdesk.app releases/macos/Billdesk.app
.venv/bin/python scripts/package_desktop.py \
  --platform macos \
  --app releases/macos/Billdesk.app \
  --build-runtime \
  --models models \
  --macos-pkg releases/macos/Billdesk-local.pkg
```

`--macos-pkg` 会额外生成本地安装包，安装目标为 `/Applications/Billdesk.app`，仅包含应用包。安装包未签名，应用采用本地临时签名。只需生成应用时可省略此选项。

以上构建用于本地测试。macOS 分发流程使用固定版本的运行时和 `--public-opencv`。依赖清单、许可证和验证步骤见[发布检查清单](docs/release-checklist.md#macos-apple-silicon-installer)。

内置解释器位于 `Contents/Resources/backend/runtime/bin/`。请在目标系统验证签名和启动流程。开发时可通过 `BILLDESK_PYTHON`、`BILLDESK_BACKEND_DIR`、`BILLDESK_MODELS` 或 `BILLDESK_DATA` 指定相关路径。

### Windows 和 Linux 独立构建

在目标操作系统上安装 Flutter 和 `uv`。从仓库根目录运行 `uv python install 3.11` 获取独立解释器，并通过[模型安装脚本](setup_models.py)准备 `models/`。打包参数 `--build-runtime --models models` 会把 Python 和离线 OCR 模型一起放入桌面包。分发前请在各平台分别验证。

- **Windows x64**。安装 Visual Studio，勾选「使用 C++ 的桌面开发」工作负载和 CMake。在 PowerShell 中运行以下命令。

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  在 Windows 上验证原生安装程序或应用包，以及后端的启动和退出。

- **Linux**。安装 GTK 3 开发头文件（`libgtk-3-dev`）、Clang、CMake、Ninja 和 `pkg-config`。在 ARM64 上，打包脚本会为内置运行时添加 PaddlePaddle CPU 版 wheel 软件源。

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```

  在 ARM64 Linux 上请将路径中的 `x64` 替换为 `arm64`。

## 从源码启动账本服务

开发时或在办公室单独运行服务，请使用 Python 3.11。下列命令适用于 POSIX shell，会下载依赖及 PP-OCRv5 检测和识别模型。

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

从仓库根目录启动服务。开发时建议把 `BILLDESK_DATA` 指向临时目录，设置 `BILLDESK_LAN_IP=127.0.0.1`，并确认所需端口空闲。

```sh
.venv/bin/python serve.py
```

打开 Flutter 桌面应用。连接其他电脑时，从登录页的「连接设置」填写 HTTPS 地址。对单独启动的服务，请从服务数据目录的 `bootstrap.token` 复制初始化码，用企业邮箱和密码创建管理员。桌面端只会为自己启动的本地服务自动填写初始化码。请妥善保管该码，完成设置后服务会删除它。

管理员邮箱的域名即工作台域名。在「成员管理」中填写同事的企业邮箱，点击「用我的企业邮箱邀请」。系统默认邮件应用会打开已填好收件人、主题和一次性激活链接的草稿。选择企业邮箱作为发件人后发送。使用网页邮箱时也可以复制邮件内容自行发送。青账无需为邀请邮件配置 SMTP。

邀请有效期为 72 小时。受邀人在桌面登录页的「连接设置」中选择邀请对应的工作台地址，点击「使用邀请链接激活」，粘贴完整链接，核对邮箱并设置密码。应用会在发送令牌前核对工作台地址。停用成员后，该成员的登录会话会失效，关联手机也会失去工作台访问权限。独立设备凭据可在「设置 → 设备与同步」管理。

在「成员管理 → 可处理主体」中，默认选择「全部主体」。选择「指定主体」可限定公司范围，并可单独开启「可处理未归属发票」。这些权限适用于复核队列、导出、月度汇总、Odoo 状态和收票日志。上传的票据若归属其他公司，会留在工作台，供有权限的同事处理。管理员拥有完整访问权限。合并客户时，权限会转移到目标客户。删除客户时，对应权限也会移除。

已配对手机继承所绑定成员的权限。未绑定成员的旧设备保留较广的读取权限，可以上传文件和保存草稿，但不能确认复核。请在「设置 → 设备与同步」中绑定成员或撤销设备访问权限。

登录后，从收件箱选择 PDF 或图片，在原件旁核对字段。确认复核后，单据才会纳入 Excel 导出。测试请使用虚构票据。单文件上限为 20 MB，桌面端 PDF 最多支持 25 页。服务在本地读取 PDF 内嵌文字，并用本地 PaddleOCR 模型识别扫描件和照片。

### 配置办公室共享账本

为运行服务的电脑配置内部 DNS 名称，并使用同事电脑信任的 TLS 证书。同事在桌面端「连接设置」中填写办公室的 HTTPS 地址。请将示例主机名和证书路径替换为实际值。

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

服务会在选定的局域网网卡上监听 `BILLDESK_WEB_ORIGIN` 指定的端口。电脑有多块网卡时，将 `BILLDESK_LAN_IP` 设为办公室网卡的地址。允许办公室网络访问该端口。本机桌面 API 和手机服务各自使用独立端口。邀请同事时请使用办公室地址。

## Odoo 18 供应商账单草稿

已登录的工作台成员可以将一张已复核的人民币单据发送到自建的 Odoo 18 社区版，生成一张供应商账单草稿（`account.move`、`in_invoice`）。连接器会读取现有主数据并创建草稿。过账、编辑和删除账单均由用户在 Odoo 中处理。公司、供应商、税项、科目和日记账需要提前建好。配对手机无法调用此接口。

处理正式账务前，请先在临时 Odoo 数据库上测试[连接器](odoo_vendor_bills.py)。如果提交后没有收到响应，请先核对已有草稿和提交状态，再决定是否重试。

### 使用限制

- 仅支持通过 XML-RPC 连接自建的 Odoo 18 社区版。请填写站点根地址，连接器会调用 `/xmlrpc/2/common` 和 `/xmlrpc/2/object`。当前未支持 Odoo Online 或其他主版本。
- 支持单一价外百分比税率，按四舍五入保留两位小数。例如未税金额 100.00、税率 6%，则税额为 6.00，价税合计 106.00。创建后，连接器会读回草稿并核对金额。
- 含税价、组合税、复合税、固定税、除法税和拆分税均不支持。税额必填，确认免税或零税额时请明确填写 `0.00`，此时生成的明细行不附加税项。
- 公司本位币须为已启用的 CNY，舍入精度为 0.01。供应商必须已经存在，名称完全一致，具有供应商身份且未配置税务映射（Fiscal Position）。
- 存在多个采购日记账时，须设置 `BILLDESK_ODOO_PURCHASE_JOURNAL`。采购税项超过八个时，须通过 `BILLDESK_ODOO_PURCHASE_TAX` 指定一个准确的税项名称。
- 重复发送时，连接器会核对青账标记和已保存的 Odoo ID，同时检查是否已有同一供应商、同一发票号码的账单。请在 Odoo 中核对冲突及远端修改，并手动过账。

### 访问权限

请使用目标公司已有的专用 Odoo 账号。该账号需要能读取公司、人民币币种、供应商、费用科目、采购日记账、采购税和发票税额分配明细，并能创建供应商账单草稿。API 密钥只保存在服务端进程的环境变量中。

以下青账接口均需要成员会话。

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` 查询状态，每次最多 200 个 ID。
- `POST /api/odoo/vendor-bills` 使用 `{"doc_ids": [1, 2]}` 发送草稿，每次最多 10 个 ID。

### 环境变量

在运行 `serve.py` 的进程中设置以下变量。示例使用占位值，请通过受保护的进程配置提供 API 密钥。除回环地址（`http://127.0.0.1:8069`、`http://localhost`、`http://[::1]:8069`）外，必须使用 HTTPS。URL 中请勿包含用户名、密钥、查询参数或 `/xmlrpc` 路径。超时时间可设为 3 至 30 秒，默认 15 秒。

```sh
export BILLDESK_ODOO_URL=https://odoo.example.test
export BILLDESK_ODOO_DB=your_database_name
export BILLDESK_ODOO_LOGIN=your_xmlrpc_user
# Supply BILLDESK_ODOO_API_KEY through the service environment.
export BILLDESK_ODOO_COMPANY='Exact Company Name'
export BILLDESK_ODOO_EXPENSE_ACCOUNT=6401
export BILLDESK_ODOO_PURCHASE_TAX='Purchase 6%'
export BILLDESK_ODOO_PURCHASE_JOURNAL=BILL
export BILLDESK_ODOO_TIMEOUT_SECONDS=15
.venv/bin/python serve.py
```

如果 Odoo 只有一个匹配的采购税项和一个采购日记账，可省略 `BILLDESK_ODOO_PURCHASE_TAX` 和 `BILLDESK_ODOO_PURCHASE_JOURNAL`。

### 发送草稿

1. 在 Odoo 中确认公司、人民币币种、供应商、费用科目、采购日记账和单一价外百分比税率。
2. 在青账中核对供应商、发票号码、日期、摘要、价税合计和税额，再确认复核人民币单据。已确认税额为零时，请明确填写零。
3. 如果本地后端由青账自行启动，请先退出青账。
4. 导出环境变量并启动 `serve.py`，然后打开青账。应用会复用 `http://127.0.0.1:8876` 上的服务，退出应用后该服务继续运行。
5. 使用成员身份发送草稿。若响应丢失，请先在 Odoo 中核对草稿，再决定是否重试。最后在 Odoo 中审核并过账。

### 使用内置后端

桌面应用启动后端时会传递自身进程的环境变量，并增加 `BILLDESK_DATA`、端口和缓存路径。从 Finder 或开始菜单启动时，应用可能读不到终端中导出的变量。建议按上文单独启动 `serve.py`，让桌面端复用已配置好 Odoo 变量的服务。

请确保该进程使用同一个账本目录。打包后的应用优先使用 `BILLDESK_DATA`，未设置时使用应用支持目录下的 `billdesk-workspace`。从源码运行时默认使用 `serve.py` 旁的 `data/`。

如需手动启动内置后端，请先导出相同的 `BILLDESK_ODOO_*` 变量，将 `BILLDESK_DATA` 设为现有账本目录。切换到打包后的 `backend` 目录，再运行相应平台的解释器。请勿将密钥写入应用包。

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

在源码目录中运行以下命令测试连接器。

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## 发票来源

在桌面工作台打开「发票来源」。「在线平台」包括「阿里云」和「邮箱收票」，「文件与设备」包括「收票目录」和「本地文件」。管理员还可配对手机。在收件箱和已复核台账中，可通过「全部来源」按每张单据记录的导入来源筛选。

[Flutter 来源列表](mobile/lib/desktop/desktop_sources.dart)列出桌面端集成。兼容版网页工作台通过[网页来源列表](static/sources.js)将各面板注册到 `#sources/<key>`。新增在线平台时，需要提供面板和控制器，负责登录、列表和下载流程。用户打开该来源时，控制器收到 `setActive(true)`，离开时收到 `setActive(false)`。上传和配对入口直接调用已有工作台操作。

### 多邮箱收票

管理员可在「设置 → 收票邮箱」添加多个 IMAP 邮箱，分别设置文件夹、首次回溯天数和自动收取间隔。成员可在「发票来源 → 邮箱收票」按邮箱查看记录，单独收取或全部收取。手动收取包括已暂停的邮箱。升级时会沿用旧邮箱的授权码和收取进度。详见[从多个邮箱收票](docs/quickstart.zh-CN.md#从多个邮箱收票)。

### 邮件链接取票与视觉核对

管理员进入「设置 → 收票邮箱」，为每个邮箱填写可信下载主机，例如 `bills.example.com`。多个主机用逗号分隔，最多 20 个，需逐一填写跳转经过的完整主机名。可以限定发件人地址。清空主机后关闭链接取票。启用后只处理收取进度以后的邮件。支持文件直链和一层静态下载页。登录、验证码和依赖网页脚本的下载需手动处理。可在收取记录中查看失败原因。

在「AI 补全」启用服务并配置视觉模型。百炼默认使用 `qwen3-vl-plus`。打开有识别文本的待复核图片或 PDF，点击「视觉核对」，确认目标服务和模型后才会发送票面图片。对照原件查看差异，手动决定是否修改。最多 5 页，重新编码的图片合计不超过 8 MiB。详见[隐私说明](PRIVACY.md)。

## 固定收票目录

打开「收票目录」即可查看或复制位于服务数据目录下的完整路径。其他程序可以向此目录交付已生成的 PDF、XML、OFD 或 ZIP 文件。为避免工作台读到尚未写完的文件，请在服务所在电脑上运行以下命令。

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

脚本先在隔离位置写入文件，写完后才将其放到最终路径。若已有同名文件，脚本会比对内容。桌面端在收票目录标签页可见时检查该目录。勾选原件后点击「导入所选」即可送交复核，原件仍保留在收票目录中。阿里云列表也可将选中原件「导出到收票目录」。如果官方页面可见的订单明细覆盖了整张发票，导出时会把 PDF 和按月分摊明细一起打包。

PDF 上限为 20 MB。ZIP 解压后的数据总量上限为 80 MB。可在 ZIP 根目录放置 UTF-8 编码的 CSV 文件，用于提供账期分摊信息。文件名和表头须与 [invoice_drop.py](invoice_drop.py) 中的 `MANIFEST` 和 `COLUMNS` 完全一致。每行引用同一 ZIP 内的一张发票，开票方、开票日期和价税合计须与 PDF 相符。缺失的账期会保留为未知。通过核验的分摊明细会显示在复核详情中，导出已复核发票时还会写入独立工作表。

## 选择阿里云发票

在运行账本服务的电脑上安装 `agent-browser` 以及 Chrome 或 Chromium。打开 Flutter 桌面端的「发票来源 → 阿里云」，进入发票列表。阿里云登录会话保存在浏览器中。若要按月份智能查找或获取本地复核建议，请在服务所在电脑上运行 Ollama 并加载 `qwen3:4b`。

### 导入已开发票

请先在阿里云控制台申请开票。青账通过已登录的控制台获取已开具的原件。

| 步骤 | 操作 | 青账如何处理 |
| --- | --- | --- |
| 连接 | 点击「连接阿里云」。如有提示，在打开的 Chrome 官方登录页选择正确账号并完成验证。 | 检测到登录返回后加载一次列表。翻页和详情查询在后台标签页完成。 |
| 查找 | 直接翻页，或在「用本地千问查找」中输入一个开票月份。 | 浏览器脚本读取官方表格和详情。按月查找时，将查询文字和日历信息发给本地千问，再用返回的月份跨页筛选已核实的开票日期。 |
| 选择和导入 | 勾选发票，点击「导入所选」送入收件箱，或「导出到收票目录」暂存原件。 | 获取并核验所选 PDF。暂存后可在「收票目录」中点击「导入所选」。直接导入标为「仅开票记录」的条目时，会保存页面可见的记录和来源截图。 |
| 复核 | 在「收件箱」中对照原件核对字段，点击「确认复核」。 | 服务在本地核对文字和金额。本地建议与可选的「AI 补全」涉及[不同的数据流向](PRIVACY.md#when-data-moves)。最终由复核人确认字段值。 |
| 导出 | 复核完成后点击「导出 Excel」。 | 导出已复核的人民币台账，以及可用的、已核实的消费月份分摊数据。发票的消费月份与开票月份可能不同。 |

点击「已导入 · 查看」可以打开已有单据。待复核的记录在「收件箱」中，复核完成后进入「已复核台账」。新条目下载或核验失败时会保持选中，方便重试。

照片或纯图片 PDF 请从桌面收件箱导入。页面内嵌文字不足时，服务会调用本地 PaddleOCR。手机拍照使用设备端文字识别。浏览器则直接读取官方发票表格。

## 手机配对

将安装了青账的手机与工作台电脑接入同一可信网络。在桌面端打开「设置 → 设备与同步 → 管理手机与配对」，选择要绑定的成员。手机端选择「连接工作台 → 扫码配对」，扫描二维码或从相册中选择二维码图片。扫码和手动输入共用同一份邀请，**有效期为 5 分钟，只能使用一次**。请妥善保管链接、配对码和二维码。

也可用系统相机扫码，在浏览器打开引导页。复制邀请链接后打开青账，点击「粘贴配对链接」，核对地址并确认。仅打开页面不会消耗邀请。如果浏览器提示本地证书警告，请改用青账内的扫码功能，应用会核验证书指纹。切换网络后请重启服务，以便新邀请显示当前地址。

配对后，手机会把新拍摄的原件和 OCR 字段提交到共享收件箱。单机收件箱中离线创建的单据可通过手机菜单勾选后提交。共享收件箱打开时，手机会检查变更。共享数据库会核对复核版本和文件哈希，台账按单据原币种导出已复核记录。

配对手机使用 TLS、证书指纹绑定和可撤销的设备令牌。管理员可在「设置 → 设备与同步」中撤销手机访问权限。已下载的原件仍会保留在手机上。数据库和工作台身份信息保存在服务数据目录。若要选择其他网卡，请在启动服务前将 `BILLDESK_LAN_IP` 设为对应网卡的局域网 IPv4 地址。

## 参与贡献

[贡献指南](CONTRIBUTING.md)介绍了分支、测试和拉取请求流程。请使用虚构样例，并按改动范围执行[开发检查](#开发检查)。安全问题请按 [SECURITY.md](SECURITY.md) 私下报告。维护者可查阅[源码发布指南](docs/source-publication.md)和[发布检查清单](docs/release-checklist.md)。

## 开发检查

安装 Python 依赖后，从仓库根目录运行以下测试。发票浏览器测试依赖 `agent-browser` 和 Chrome 或 Chromium。邀请测试使用 Playwright Firefox 打开隔离的邮件编辑窗口。要执行该测试，请先运行 `.venv/bin/python -m playwright install firefox` 安装浏览器。

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

进入 `mobile/` 目录执行 Flutter 手机端和桌面端检查。

```sh
flutter pub get
flutter analyze
flutter test
```

返回仓库根目录，使用临时账本、临时端口和内置样例运行 macOS 桌面端到端测试。

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

如需演练旧版升级，请单独准备 `0.4.1` 应用包，并将下面的路径替换为该应用包的路径。

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
