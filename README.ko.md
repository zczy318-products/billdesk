# Billdesk

[English](README.md) · [简体中文](README.zh-CN.md) · [Español](README.es.md) · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · [Français](README.fr.md) · [Deutsch](README.de.md) · [日本語](README.ja.md) · **한국어**

Billdesk는 로컬 환경에서의 데이터 처리와 저장을 우선하는 청구서 관리 도구입니다. Flutter 기반 데스크톱 앱에서 청구서와 영수증을 가져와 분류하고 검토할 수 있으며, 문서 간 연결과 내보내기도 지원합니다. 워크스페이스 서비스는 서비스가 실행되는 컴퓨터의 SQLite 데이터베이스에 원본, 추출한 필드, 검토 이력을 저장합니다. 휴대폰을 페어링하면 같은 장부에 등록할 영수증을 촬영할 수 있습니다.

![회사별·비용 항목별 월 합계와 최근 6개월 추이를 보여 주는 Billdesk 개요 화면](docs/screenshots/overview-en.png)

*데스크톱 앱은 영어와 중국어 간체를 지원합니다. 화면에 표시된 데이터는 모두 가상입니다.*

<details>
<summary>받은편지함과 청구서 검토 화면 보기</summary>

![가져온 문서 두 건이 검토를 기다리는 받은편지함](docs/screenshots/inbox-en.png)

![청구서 원본과 추출한 항목을 나란히 비교하는 검토 화면](docs/screenshots/review-en.png)

</details>

먼저 [데스크톱 빠른 시작 가이드(중국어)](docs/quickstart.zh-CN.md)를 읽어 보세요. 처음에는 가상의 문서로 사용해 보세요. 소스에서 직접 실행하려면 [서비스 설정](#소스에서-공유-서비스-시작하기)을, 장부를 공유하려면 [사내 네트워크 설정](#사내-네트워크에서-워크스페이스-공유하기)을 참고하세요.

**커뮤니티용 소스 미리 보기 [v0.5.0](CHANGELOG.md)** 버전은 [빌드 11](mobile/pubspec.yaml)이며 [Apache License 2.0](LICENSE)이 적용됩니다. 이 미리 보기 버전은 소스 코드로만 제공됩니다. 로컬에서 사용해 보려면 [데스크톱 빌드 안내](#macos에서-빌드-및-패키지-만들기)를 따르거나 [서비스를 실행하세요](#소스에서-공유-서비스-시작하기).

서비스 제공업체에 연결하거나 장부를 공유하기 전에 [데이터 및 개인정보 보호](PRIVACY.md)를 읽어 보세요. 보안 취약점이 의심되면 [비공개 보안 신고 절차](SECURITY.md)를 따르세요. 그 밖의 변경 사항은 [기여 가이드](CONTRIBUTING.md)를 참고하세요.

## 데스크톱 설정 및 인터페이스 언어

오른쪽 상단의 톱니바퀴 아이콘을 클릭하거나 macOS에서는 **Command + ,**, Windows와 Linux에서는 **Ctrl + ,** 단축키를 눌러 **Settings** 메뉴를 엽니다. 앱의 인터페이스 언어는 중국어 간체와 영어만 지원합니다. **General**에서 **Simplified Chinese** 또는 **English**를 선택하고 화면 모드를 **System**, **Light**, **Dark** 중에서 고릅니다. 기본적으로 운영체제의 화면 모드 설정을 따릅니다. 데스크톱 앱은 이 설정을 로컬에 저장합니다. 로그인 화면과 모바일 받은편지함에서는 계속 지구본 아이콘으로 언어 메뉴를 열 수 있습니다.

**Workspace connection**에서는 연결 대상을 전환하기 전에 로컬 또는 사내 주소로 연결을 테스트할 수 있습니다. **About Billdesk**에서는 앱 버전, 업데이트 채널, 라이선스 전문을 확인할 수 있습니다. 업데이트 피드가 없는 로컬 빌드에는 채널 상태가 표시됩니다. 관리자는 **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox**, **Integrations**를 관리할 수 있습니다. 서비스는 환경 변수에서 Odoo 인증 정보를 읽습니다. Odoo 상태를 확인할 때는 Odoo에 접속하지 않고 로컬에서 해당 설정을 검증합니다.

Billdesk의 초기 표시 언어는 중국어 간체입니다. 초대 페이지, 휴대폰 페어링 페이지, 선택적으로 사용하는 웹 워크스페이스에는 언어 선택 메뉴가 있습니다. 선택한 언어는 앱별로, 브라우저에서는 출처(origin)별로 저장됩니다. 웹 워크스페이스에서 언어를 변경하면 현재 페이지를 다시 불러오므로 편집 내용을 먼저 저장하세요.

언어 설정은 인터페이스의 항목 이름과 번역을 지원하는 서비스 메시지에 적용됩니다. 원본 문서, 인식된 텍스트, 회사명, 저장된 분류 값, 스프레드시트 서식은 그대로 유지됩니다.

## 데이터 및 백업

소스에서 실행하는 서비스는 기본적으로 `data/`를 사용합니다. 패키지로 설치한 데스크톱 앱은 기본적으로 애플리케이션 지원 디렉터리 아래의 `billdesk-workspace`를 사용해 백엔드를 시작합니다. `BILLDESK_DATA`가 설정되어 있으면 해당 경로를 우선합니다. 사내 공유가 꺼져 있어도 서비스는 루프백 주소와 선택한 네트워크 주소에서 휴대폰 전용 HTTPS 리스너를 별도로 시작합니다.

데스크톱 OCR은 서비스 호스트에서 실행됩니다. **AI fill**을 활성화하고 실행을 요청하면 인식된 청구서 텍스트가 설정된 제공업체로 전송됩니다. 서비스는 AI 키와 메일함 비밀번호를 로컬의 `data/*.secret` 파일에 평문으로 저장합니다. 파일의 POSIX 권한 모드는 `0600`입니다. 서비스 계정과 해당 계정의 파일에 대한 접근을 제한하세요.

관리자는 **Settings → Data and backups**에서 암호화된 SQLite 스냅샷을 만들고 장부에서 선택한 테이블을 복원할 수 있습니다. 스냅샷에는 별도 파일로 보관된 인증 정보가 포함되지 않습니다. 디렉터리 전체를 복사하면 사용 중인 데이터베이스, 평문으로 저장된 비밀 정보, 백업 키가 함께 복사될 수 있습니다. [백업 및 복구 범위](PRIVACY.md#backup-and-recovery-boundaries)를 참고하세요.

## 청구서 가져오기

받은편지함에 PDF, 사진 또는 청구서 XML 파일을 업로드합니다. 서비스는 PDF에 포함된 텍스트와 지원 형식의 XML을 직접 읽고 스캔 문서에는 로컬 OCR을 사용합니다. 중국 본토의 전자 증치세 세금계산서, 영문 상업송장, Peppol BIS Billing 3 규격의 UBL 청구서 및 대변전표(credit note) 파일을 인식합니다. OFD와 인식하지 못한 XML도 나중에 검토할 수 있도록 원본을 보관합니다. Peppol 지원 범위는 파일 가져오기로 한정됩니다.

비용을 승인하기 전에 청구서의 총액, 통화, 발행일을 검토하세요. 지급액과 잔액은 별도 필드로 관리됩니다. 날짜나 통화가 모호하면 확인이 필요합니다. 견적서, 견적송장, 대변전표는 일반 비용에서 제외됩니다. 내용이 일치하는 PDF와 XML 원본은 하나의 레코드로 관리하며, 내용이 충돌하는 원본에는 검토가 필요하다는 표시가 붙습니다. 장부에서는 통화별로 합계를 집계하고 내보내는 각 행에 통화를 표시합니다. 현재 Odoo 공급업체 청구서 초안 연동 기능은 CNY만 지원합니다.

### 청구서 귀속 고객사 및 분류

관리자는 공유 워크스페이스에 고객사를 추가할 수 있습니다. 평소처럼 파일을 가져올 수도 있고, 파일을 가져오거나 문서를 촬영하기 전에 고객사를 미리 선택할 수도 있습니다. Billdesk는 구매자와 판매자를 고객사 목록과 대조합니다. 구매자가 일치하면 매입, 판매자가 일치하면 매출로 판단합니다. 귀속 후보가 여럿이거나 선택한 고객사와 일치하지 않으면 검토 대상으로 보냅니다. 검토자는 사유를 확인하고 귀속 회사를 직접 지정할 수 있습니다.

청구서마다 귀속 회사, 거래 방향, 문서 유형, 비용 분류를 각각 하나씩 지정하고 필요에 따라 프로젝트 태그를 여러 개 추가할 수 있습니다. 태그는 항목을 그룹화하는 데 사용하며 청구 금액을 나누거나 중복 계산하지 않습니다. 검토 중에 구성원은 선택한 고객사, 공급업체, 품목 키워드 조합에 대한 규칙을 등록할 수 있습니다. 이후 조건에 맞는 청구서에는 수정한 분류와 태그가 적용됩니다. 받은편지함이나 검토 완료 장부에서 이러한 기준으로 필터링하고, 선택한 승인 내역을 CSV 또는 Excel로 내보낼 수 있습니다.

고객사 라벨은 기존 공유 워크스페이스 안에서 사용하는 분류 기준입니다. 워크스페이스 구성원 자격과 기기 페어링에 따라 접근 권한이 결정되며, 관리자는 구성원이 특정 법인에만 접근하도록 제한할 수 있습니다(**Members** 참조). Odoo 공급업체 청구서 커넥터는 분류된 청구서 중 설정된 Odoo 회사에 귀속되는 매입 건만 허용합니다.

## 저장소 구성

- [데스크톱 서비스](serve.py)는 Flutter 클라이언트가 공통으로 사용하는 로컬 API를 제공합니다. `resources/`의 서비스 리소스에는 번역, 휴대폰 페어링 페이지, 구성원 초대 안내가 포함됩니다. [기존 웹 작업 공간](static/)은 선택 사항입니다.
- [Alibaba Cloud 페이지 스크립트](browser/aliyun/)는 연결된 브라우저에서 청구서 목록, 세부 정보, PDF를 읽습니다.
- [Flutter 앱](mobile/)에는 macOS, Windows, Linux용 데스크톱 작업 공간과 Android 및 iOS용 모바일 클라이언트가 들어 있습니다. 공용 샘플 청구서가 포함된 경우 `mobile/assets/samples/`에서 찾을 수 있습니다.
- [데스크톱 패키징 스크립트](scripts/package_desktop.py)는 백엔드를 앱에 함께 묶습니다. [macOS 검증 스크립트](scripts/verify_macos_app.py)는 임시 데이터로 패키징된 앱의 동작을 확인합니다.

소스 아카이브에는 로컬 워크스페이스(`data/`), 다운로드한 OCR 모델 가중치(`models/`), 패키징한 빌드(`releases/`)를 포함하지 마세요.

## 라이선스

Billdesk에는 [Apache License, Version 2.0](LICENSE)이 적용됩니다. 함께 제공되는 Barlow Condensed 글꼴에는 [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt)이 적용됩니다. 빌드를 배포하기 전에 [타사 소프트웨어 고지 사항](THIRD_PARTY_NOTICES.md)에서 의존성, 네이티브 라이브러리, 모델 관련 확인 사항을 살펴보세요.

## Flutter 데스크톱 작업 공간

`mobile/`의 Flutter 앱은 macOS, Windows, Linux에서 네이티브 데스크톱 작업 공간을 실행하며 iOS와 Android에서는 기존 모바일 받은편지함을 그대로 제공합니다.

- **인증.** 데스크톱 앱은 구성원 세션(`/api/auth/*`, `billdesk_session`)을 사용합니다. 페어링된 휴대폰은 별도의 기기 토큰을 사용합니다.
- **백엔드 시작 및 종료.** 데스크톱 앱은 시작할 때 설정된 워크스페이스 URL에 연결할 수 있는지 확인합니다. 기본값은 `http://127.0.0.1:8876`이며 `BILLDESK_DESKTOP_URL` 또는 앱 내 워크스페이스 전환 메뉴에서 변경할 수 있습니다. 이미 실행 중인 Billdesk 서비스가 있으면 해당 서비스를 재사용하고 앱을 종료해도 서비스를 중지하지 않습니다. 실행 중인 서비스가 없고 연결 대상이 루프백 주소라면 `serve.py`를 찾아 실행합니다. 이 파일은 앱에 포함된 `backend/` 디렉터리(개발 시에는 저장소 루트)에서 찾습니다. 앱을 종료할 때는 직접 시작한 자식 프로세스만 중지합니다.
- **로컬 배포.** 로컬 데스크톱 패키지에는 기본적으로 온라인 업데이트 피드가 설정되어 있지 않습니다. 일회용 테스트 키 쌍과 로컬 피드로 서명된 업데이트 과정을 로컬에서 미리 시험하려면 `scripts/rehearse_local_update.py`를 사용하세요.

### 데스크톱 및 공유 서비스 모드

| 설치 방식 | 시작 방법 | 브라우저에서 워크스페이스 주소를 열었을 때 표시되는 내용 |
| --- | --- | --- |
| 독립 실행형 데스크톱 | Billdesk를 엽니다. 앱이 함께 제공된 서비스를 시작하고 최초 실행 시 자체 설정 코드를 읽습니다. | 데스크톱 연결 안내 및 구성원 초대용 복사 버튼 |
| 기존 사내 또는 로컬 서비스 | `serve.py`를 별도로 실행하고 데스크톱 앱에서 연결합니다. | 관련 파일이 설치되어 있으면 기존 웹 작업 공간이 표시되고, `BILLDESK_LEGACY_WEB=0`이면 초대 안내가 표시됩니다. |
| 브라우저 호환 기능을 갖춘 데스크톱 | 빌드할 때 `--legacy-web` 옵션을 추가해 `scripts/package_desktop.py`를 실행합니다. | 브라우저 로그인과 계정 활성화를 지원하는 기존 웹 작업 공간 |

계속 브라우저로 작업하는 사용자가 있다면 호환 패키지를 선택하세요. 기본 패키지에는 `static/`이 포함되지 않습니다. 웹 작업 공간을 다시 활성화하려면 해당 파일이 포함된 빌드를 사용하고 서비스 환경에서 `BILLDESK_LEGACY_WEB=0`을 제거하세요. 이 설정은 `serve.py`를 실행하는 프로세스에 적용해야 합니다. 앱은 기존 서비스를 재사용할 때 해당 서비스의 설정을 변경하지 않습니다. 모드를 전환할 때도 같은 워크스페이스 데이터 디렉터리를 사용하세요.

모드를 전환해도 로컬 API, 사내용 HTTPS 리스너, 권한, 별도의 휴대폰 리스너는 그대로 유지됩니다. 휴대폰 카메라로도 계속 페어링 페이지를 열 수 있습니다. 개발 시 `BILLDESK_AUTOSTART=0`을 설정하면 데스크톱 앱이 기존 서비스만 사용합니다.

새로운 작업 흐름은 Flutter를 대상으로 개발합니다. 전환 기간에는 호환성 유지와 보안 수정을 위해 기존 웹 작업 공간도 유지 관리하세요. 데스크톱 검토 화면에서는 구매자와 공급업체 세부 정보, 납세자 식별 번호, 문서 유형, 소계, 지급액, 잔액, 여섯 가지 비용 분류를 모두 확인할 수 있습니다. 일괄 검토에서는 회사를 개별적으로 확인할 수 있고 공통 청구서 유형 목록을 사용할 수 있습니다. 데스크톱 파일 선택 창에서는 여러 파일을 선택할 수 있습니다. 웹 작업 공간을 종료하기 전에 브라우저의 끌어다 놓기 기능과 화면 내에서 여러 원본을 탐색하는 기능이 데스크톱과 어떻게 다른지 확인해야 합니다.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### macOS에서 빌드 및 패키지 만들기

Apple Silicon용 앱을 로컬에서 빌드하려면 먼저 [소스 실행 환경 설정](#소스에서-공유-서비스-시작하기)을 마쳐 `.venv`를 만들고 모델을 다운로드하세요. Flutter, Xcode, `uv`와 설치 위치를 옮길 수 있는 독립 실행형 Python 3.11(`uv python install 3.11 --python-preference only-managed`)을 설치하세요. 대상 경로 `releases/macos/Billdesk.app`이 사용 중이지 않은지 확인한 뒤 저장소 루트에서 다음 명령을 실행합니다. 생성된 로컬 패키지를 재배포하기 전에 [네이티브 라이브러리 및 모델 검토](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview)가 필요합니다.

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

`--macos-pkg`를 지정하면 `/Applications/Billdesk.app`에 앱을 설치하는 로컬용 Installer 패키지도 생성합니다. 패키지에는 앱 번들만 넣습니다. 패키지는 서명되지 않으며 앱에는 로컬 임시 서명(ad hoc)을 사용합니다. 앱만 빌드하려면 이 옵션을 생략하세요.

이 빌드는 로컬에서만 사용하세요. 별도의 macOS 배포 절차에서는 `--public-opencv`와 동결된 런타임을 사용합니다. 구성 요소 목록, 라이선스, 검증 단계는 [릴리스 체크리스트](docs/release-checklist.md#macos-apple-silicon-installer)를 참고하세요.

번들에 포함된 인터프리터는 `Contents/Resources/backend/runtime/bin/`에 있습니다. 대상 시스템에서 서명과 앱 실행을 확인하세요. 개발 중에는 `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS` 또는 `BILLDESK_DATA`로 자동 감지되는 경로를 재정의할 수 있습니다.

### Windows 및 Linux용 독립 실행형 빌드

대상 운영체제에서 Flutter와 `uv`를 사용해 빌드합니다. 저장소 루트에서 `uv python install 3.11`을 실행해 독립 실행형 인터프리터를 설치합니다. [모델 설정 스크립트](setup_models.py)로 `models/` 디렉터리를 준비하세요. `--build-runtime --models models` 옵션을 지정하면 데스크톱 번들에 Python과 오프라인 OCR 모델이 포함됩니다. 배포 전에 대상 환경별로 각 빌드를 독립적으로 검증하세요.

- **Windows x64.** **Desktop development with C++** 워크로드와 CMake를 포함해 Visual Studio를 설치합니다. PowerShell에서 다음 명령을 실행하세요.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Windows에서 네이티브 설치 프로그램 또는 번들을 검증하고 백엔드가 정상적으로 시작되고 종료되는지 확인하세요.

- **Linux.** GTK 3 개발용 헤더(`libgtk-3-dev`), Clang, CMake, Ninja, `pkg-config`를 설치합니다. ARM64에서는 패키징 도구가 내장 런타임을 위해 PaddlePaddle CPU용 wheel 패키지의 다운로드 소스를 추가합니다.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (ARM64 Linux 호스트에서는 `x64`를 `arm64`로 바꾸세요.)

## 소스에서 공유 서비스 시작하기

개발용으로 또는 사내에 설치해 서비스를 별도로 실행하려면 Python 3.11을 사용하세요. 아래 명령은 POSIX 셸을 기준으로 합니다. 설치 과정에서 의존 패키지와 PP-OCRv5 텍스트 검출 및 인식 모델을 다운로드합니다.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

저장소 루트에서 서비스를 시작합니다. 개발 시에는 나중에 삭제해도 되는 디렉터리를 `BILLDESK_DATA`로 지정하고, `BILLDESK_LAN_IP=127.0.0.1`을 설정한 뒤 필요한 포트가 비어 있는지 확인하세요.

```sh
.venv/bin/python serve.py
```

Flutter 데스크톱 앱을 엽니다. HTTPS로 다른 워크스테이션에 연결하려면 로그인 화면에서 **Connection settings**를 사용하세요. 서비스를 별도로 시작한 경우 서비스 데이터 디렉터리의 `bootstrap.token`에서 설정 코드를 복사하고 회사 이메일 주소와 비밀번호로 관리자 계정을 만듭니다. 데스크톱 앱은 직접 시작한 로컬 서비스에 연결할 때만 이 필드를 자동으로 채웁니다. 설정 코드는 외부에 공개하지 마세요. 설정이 끝나면 서비스가 코드를 삭제합니다.

관리자 이메일 주소의 도메인이 워크스페이스 도메인이 됩니다. **Members**에서 동료의 회사 이메일 주소를 입력하고 **Invite from my work email**을 선택하면 기본 이메일 앱에서 초안이 열립니다. 받는 사람, 제목, 일회용 활성화 링크가 자동으로 입력됩니다. 발신 계정으로 회사 계정을 선택하고 이메일을 보내세요. 기본 이메일 앱 없이 웹메일을 사용한다면 메시지를 웹메일에 복사해도 됩니다. 이 초대를 보내기 위해 Billdesk에서 SMTP를 설정할 필요는 없습니다.

초대는 72시간 후에 만료됩니다. 데스크톱 로그인 화면에서 **Connection settings**를 열고 초대에 기재된 워크스페이스 주소를 선택합니다. **Activate with link**를 선택하고 링크 전체를 붙여 넣은 다음 이메일 주소를 확인하고 비밀번호를 설정합니다. 앱은 토큰을 보내기 전에 워크스페이스 주소를 확인합니다. 구성원을 비활성화하면 해당 구성원의 워크스페이스 로그인 세션이 모두 무효화됩니다. 연결된 휴대폰도 워크스페이스에 접근할 수 없게 됩니다. 별도의 기기 인증 정보는 **Settings → Devices and sync**에서 관리합니다.

**Members**의 **Assigned entities**에서 접근 권한을 관리합니다. 기본값은 **All entities**입니다. 특정 회사에만 접근하도록 제한하려면 **Selected entities**를 선택하고 필요에 따라 **Allow access to unassigned invoices**를 활성화합니다. 이 제한은 검토 대기 목록, 내보내기, 월별 요약, Odoo 상태, 메일함 로그에 적용됩니다. 업로드한 문서가 다른 회사에 배정되면 해당 회사에 접근할 권한이 있는 동료가 사용할 수 있도록 워크스페이스에 남겨 둡니다. 관리자는 모든 항목에 접근할 수 있습니다. 고객사를 병합하면 해당 고객사에 부여된 접근 권한이 병합 대상 고객사로 이전됩니다. 고객사를 삭제하면 해당 권한도 삭제됩니다.

페어링된 휴대폰에는 연결된 구성원의 접근 권한이 적용됩니다. 구성원과 연결되지 않은 기존 방식의 휴대폰은 여전히 광범위한 읽기 권한을 가지며 파일 업로드와 초안 저장도 가능하지만 승인할 수는 없습니다. **Settings → Devices and sync**에서 해당 휴대폰을 구성원과 연결하거나 접근 권한을 취소하세요.

로그인한 후 받은편지함에서 PDF 또는 이미지를 선택합니다. 각 원본 옆에 표시된 필드를 검토하고 청구서를 승인하면 Excel 내보내기 대상에 포함됩니다. 테스트에는 가상의 영수증을 사용하세요. 파일 크기는 개당 20 MB로 제한됩니다. 데스크톱에서는 PDF 한 개당 최대 25페이지를 지원합니다. PDF에 포함된 텍스트는 로컬에서 읽습니다. 스캔 문서와 사진에는 로컬 PaddleOCR 모델을 사용합니다.

### 사내 네트워크에서 워크스페이스 공유하기

다른 데스크톱 클라이언트와 장부를 공유하려면 호스트 컴퓨터에 내부 DNS 이름과 클라이언트 컴퓨터가 신뢰하는 TLS 인증서를 설정합니다. 동료들은 데스크톱 앱의 **Connection settings**에 사내용 HTTPS 주소를 입력합니다. 아래 예시의 호스트와 인증서 관련 경로를 실제 값으로 바꾸세요.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

서비스는 선택한 LAN 어댑터에서 `BILLDESK_WEB_ORIGIN`에 지정된 포트로 연결을 기다립니다. 컴퓨터에 어댑터가 여러 개라면 `BILLDESK_LAN_IP`에 사내 네트워크 인터페이스의 주소를 설정합니다. 사내 네트워크에서 해당 포트로 접근할 수 있도록 허용하세요. 루프백 데스크톱 API와 휴대폰 리스너는 각각 별도의 포트를 사용합니다. 동료를 초대할 때는 사내용 URL을 사용하세요.

## Odoo 18 공급업체 청구서 초안

워크스페이스에 로그인한 구성원은 승인된 CNY 청구서 한 건을 자체 호스팅하는 Odoo 18 Community에 공급업체 청구서 초안 한 건(`account.move`, `in_invoice`)으로 보낼 수 있습니다. 커넥터는 기존 기준 정보를 읽어 해당 초안을 만듭니다. 청구서를 전기하거나 수정 또는 삭제하지 않으며, 회사, 공급업체, 세금, 계정과목, 분개장도 생성하지 않습니다. 페어링된 휴대폰에서는 이 API를 사용할 수 없습니다.

실제 회계 기록에 사용하기 전에 폐기 가능한 Odoo 데이터베이스에서 [커넥터](odoo_vendor_bills.py)를 테스트하세요. 응답을 받지 못했다면 다시 시도하기 전에 기존 초안과 전송 상태를 확인하세요.

### 제한 사항

- XML-RPC를 통해 연결하는 자체 호스팅 Odoo 18 Community가 대상입니다. URL은 사이트 루트 주소입니다. 커넥터는 `/xmlrpc/2/common`과 `/xmlrpc/2/object`를 호출합니다. Odoo Online과 다른 메이저 버전은 지원 범위에 포함되지 않습니다.
- 커넥터는 세전 가격에 단일 세율을 적용하는 방식만 허용하며, 금액은 0.01 단위로 반올림합니다. 세전 금액이 100.00이고 세율이 6%이면 세액은 6.00, 합계는 106.00입니다. 생성한 초안을 다시 읽어 확인하며 금액이 반드시 일치해야 합니다.
- 가격에 세금이 포함된 방식, 그룹세, 복합세, 정액세, 나눗셈 방식의 세금, 분할 세금은 허용되지 않습니다. 세액이 비어 있어도 전송할 수 없습니다. 전송 전에 `0.00` 또는 확인된 세액을 입력하세요. `0.00`을 명시하면 세금이 적용되지 않는 명세 행이 생성됩니다.
- 회사 통화는 활성화된 CNY여야 하며 반올림 단위는 0.01이어야 합니다. 이름이 정확히 일치하는 거래처가 이미 공급업체로 등록되어 있어야 하며, 해당 거래처에 Fiscal Position(세무 포지션)이 설정되어 있으면 안 됩니다.
- 매입 분개장이 두 개 이상이면 `BILLDESK_ODOO_PURCHASE_JOURNAL`을 지정해야 합니다. 매입세 항목이 8개를 초과하면 `BILLDESK_ODOO_PURCHASE_TAX`에 세금 항목 하나의 정확한 이름을 설정해야 합니다.
- 다시 전송할 때 커넥터는 Billdesk 식별 표시와 저장된 Odoo ID를 확인합니다. 공급업체와 청구서 번호가 같은 공급업체 청구서가 이미 있는지도 확인합니다. 충돌과 원격에서 수정된 내용은 Odoo에서 검토하세요. 전기는 계속 수동으로 처리합니다.

### 접근 권한

대상 회사에 이미 등록된 Odoo 전용 사용자 계정을 사용하세요. 이 사용자는 회사, CNY, 공급업체, 비용 계정, 매입 분개장, 매입세, 청구서 세액 배분 명세를 읽고 공급업체 청구서 초안을 작성할 수 있어야 합니다. 해당 사용자의 API 키는 서버 프로세스의 환경 변수에만 저장하세요.

다음 Billdesk API 경로를 사용하려면 구성원 세션이 필요합니다.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2`로 상태를 조회합니다. ID는 최대 200개까지 지정할 수 있습니다.
- `POST /api/odoo/vendor-bills`에 `{"doc_ids": [1, 2]}`를 전달해 초안을 보냅니다. ID는 최대 10개까지 지정할 수 있습니다.

### 환경 변수

`serve.py`를 실행하는 프로세스에 다음 환경 변수를 설정합니다. 예시의 값은 실제 설정값으로 바꾸세요. API 키는 보호된 프로세스 설정을 통해 제공하세요. 루프백 주소(`http://127.0.0.1:8069`, `http://localhost`, `http://[::1]:8069`)를 제외하고는 HTTPS가 필수입니다. URL에 사용자 이름, 키, 쿼리 문자열 또는 `/xmlrpc` 경로를 넣지 마세요. 시간 제한은 선택 사항으로 3초에서 30초 사이로 설정할 수 있습니다. 기본값은 15초입니다.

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

Odoo에서 조건에 맞는 매입세 항목과 매입 분개장이 각각 하나씩만 있으면 `BILLDESK_ODOO_PURCHASE_TAX`와 `BILLDESK_ODOO_PURCHASE_JOURNAL`을 생략할 수 있습니다.

### 초안 보내기

1. Odoo에서 회사, CNY, 공급업체, 비용 계정, 매입 분개장, 세전 가격에 단일 세율을 적용하는 세금 항목을 확인합니다.
2. Billdesk에서 CNY 청구서를 승인하기 전에 공급업체, 청구서 번호, 날짜, 적요, 세금 포함 총액, 세액을 확인합니다. 세액이 0으로 확인된 경우 0을 명시적으로 입력하세요.
3. Billdesk가 직접 시작한 로컬 백엔드를 실행 중이라면 Billdesk를 종료합니다.
4. 환경 변수를 내보내고 `serve.py`를 시작합니다. 그런 다음 Billdesk를 엽니다. 앱은 `http://127.0.0.1:8876`에서 실행 중인 서비스를 재사용하며 종료할 때 해당 프로세스를 중지하지 않습니다.
5. 구성원 세션에서 전송합니다. 응답을 받지 못하면 재시도 전에 Odoo의 초안과 전송 내역을 대조하세요. Odoo에서 초안을 검토하고 전기합니다.

### 패키지에 포함된 백엔드

데스크톱 앱은 직접 시작하는 백엔드에 자체 프로세스 환경을 복사하고 `BILLDESK_DATA`, 포트, 캐시 경로를 추가합니다. Finder나 Windows의 Start 메뉴에서 앱을 실행하면 터미널에서 내보낸 환경 변수가 전달되지 않을 수 있습니다. 위에서 설명한 대로 `serve.py`를 별도로 실행해 앱이 Odoo 환경 변수가 이미 설정된 프로세스를 재사용하도록 하는 것이 좋습니다.

해당 프로세스가 같은 장부를 참조하도록 설정하세요. 패키지로 설치한 앱은 `BILLDESK_DATA`가 설정되어 있으면 그 값을 사용합니다. 그렇지 않으면 애플리케이션 지원 디렉터리 아래의 `billdesk-workspace`를 사용합니다. 체크아웃한 소스에서 실행하면 `data/`를 사용합니다. 이 디렉터리는 `serve.py`와 같은 위치에 있습니다.

앱에 포함된 백엔드를 수동으로 시작하려면 번들의 `backend` 폴더를 작업 디렉터리로 설정하고 해당 플랫폼용 인터프리터를 실행하세요.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

먼저 동일한 `BILLDESK_ODOO_*` 환경 변수를 내보내고 `BILLDESK_DATA`를 기존 워크스페이스 디렉터리로 설정합니다. 앱 번들에 비밀 정보를 기록하지 마세요.

체크아웃한 소스에서 커넥터를 검증합니다.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## 청구서 가져오기 경로

데스크톱 워크스페이스에서 **Sources**를 엽니다. **Online platforms**에서 **Alibaba Cloud** 또는 **Mail intake**를 선택합니다. **Files and devices**에서는 **Intake folder** 또는 **Local files**를 사용합니다. 관리자는 휴대폰을 페어링할 수도 있습니다. 받은편지함과 검토 완료 장부에서는 **All sources**를 사용해 문서별로 기록된 가져오기 경로에 따라 필터링할 수 있습니다.

[Flutter 소스 카탈로그](mobile/lib/desktop/desktop_sources.dart)에는 데스크톱 연동 기능이 나열되어 있습니다. 기존 웹 작업 공간에서는 [소스 카탈로그](static/sources.js)가 각 패널을 `#sources/<key>`에 등록합니다. 온라인 제공업체를 추가할 때는 해당 업체의 로그인, 목록 조회, 다운로드 절차를 처리할 전용 패널과 컨트롤러를 제공합니다. 사용자가 해당 소스를 열면 컨트롤러에 `setActive(true)`가 전달되고, 화면을 벗어나면 `setActive(false)`가 전달됩니다. 업로드와 페어링 항목은 워크스페이스의 기존 동작을 직접 호출합니다.

## 청구서 전달용 고정 폴더

**Intake folder**를 열면 서비스 데이터 디렉터리 아래에 있는 전달 폴더의 정확한 경로를 확인하거나 복사할 수 있습니다. 파일을 생성하는 쪽에서는 작성이 완료된 PDF, XML, OFD 또는 ZIP 파일을 이 폴더에 전달할 수 있습니다. 파일 전달을 원자적으로 처리하려면 서비스 호스트에서 다음 명령을 실행하세요.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

파일 전달 도구는 외부에서 볼 수 없는 위치에 파일을 임시 저장하고 쓰기가 끝난 뒤에만 최종 파일 이름을 노출합니다. 같은 이름의 파일이 이미 있으면 내용이 일치하는지 확인합니다. 데스크톱 앱은 해당 탭이 화면에 표시되는 동안 이 디렉터리를 확인합니다. 원하는 원본을 선택하고 **Import selected**를 클릭해 검토 대상으로 보냅니다. 원본은 전달 폴더에 남습니다. Alibaba Cloud 목록에서도 **Export to intake folder**를 사용해 선택한 원본을 내보낼 수 있습니다. 공식 화면에 표시된 주문 명세의 합계가 청구서 전체 금액과 일치하면 PDF와 해당 명세의 월별 배분 내역을 함께 묶어 내보냅니다.

PDF는 최대 20 MB까지 허용됩니다. ZIP은 압축 해제 후 데이터 크기가 최대 80 MB여야 합니다. 필요하면 ZIP 최상위에 UTF-8 CSV 파일을 넣어 청구 금액 배분 내역을 제공할 수 있습니다. 파일 이름과 헤더는 [invoice_drop.py](invoice_drop.py)의 `MANIFEST`와 `COLUMNS` 정의에 정확히 맞추세요. 각 행은 같은 ZIP 안에 있는 청구서 한 건을 참조합니다. 발행자, 발행일, 세금 포함 총액은 해당 PDF와 일치해야 합니다. 청구 기간이 누락된 경우 미상으로 유지됩니다. 검증된 배분 내역은 검토 상세 화면에 표시되며 승인된 청구서를 내보낼 때 별도의 워크시트에 기록됩니다.

## Alibaba Cloud 청구서 선택하기

서비스 호스트에 `agent-browser`와 Chrome 또는 Chromium을 설치합니다. Flutter 데스크톱 앱에서 **Sources → Alibaba Cloud**를 선택해 청구서 목록을 엽니다. Alibaba Cloud 로그인 세션은 브라우저가 유지합니다. 로컬에서 월별 검색을 실행하거나 검토 시 추천 값을 받으려면 서비스 호스트에서 `qwen3:4b` 모델로 Ollama를 실행하세요.

### 발행된 청구서 가져오기

먼저 Alibaba Cloud 콘솔에서 발행을 요청하세요. Billdesk는 로그인된 콘솔을 통해 발행된 청구서 원본을 가져옵니다.

| 단계 | 사용자 작업 | 워크스페이스에서 처리하는 작업 |
| --- | --- | --- |
| 연결 | **Connect to Alibaba Cloud**를 선택합니다. 안내가 표시되면 공식 사이트가 열린 Chrome 창에서 올바른 계정으로 로그인하고 인증을 완료합니다. | 로그인 후 돌아온 것을 감지해 목록을 한 번 불러옵니다. 페이지 이동과 세부 정보 조회는 백그라운드 탭에서 처리합니다. |
| 찾기 | 페이지를 넘겨 보거나 **Search with local Qwen**에서 발행 월을 한 달만 지정합니다. | 브라우저 스크립트로 공식 목록 표와 세부 정보를 읽습니다. 월별 검색에서는 검색어와 달력 관련 정보를 로컬 Qwen에 보냅니다. 반환된 연월을 기준으로 여러 페이지에 걸쳐 검증된 발행일을 필터링합니다. |
| 선택 및 전달 | 원하는 행을 선택합니다. 검토용 받은편지함으로 보내려면 **Import selected**를, 원본을 나중에 가져오도록 임시 저장하려면 **Export to intake folder**를 선택합니다. | 선택한 PDF를 가져와 검증합니다. 임시 저장한 파일은 준비가 되면 **Intake folder**를 열고 **Import selected**를 선택해 가져옵니다. 직접 가져올 때 **Invoice record only**를 선택하면 화면에 보이는 기록과 출처 화면의 스크린샷을 저장합니다. |
| 검토 | **Inbox**를 열어 각 필드를 원본과 대조한 다음 **Confirm review**를 선택합니다. | 서비스가 로컬에서 텍스트와 금액을 확인합니다. 로컬 추천 기능과 선택적으로 외부 제공업체를 이용하는 **AI fill**은 [데이터 이동 경로가 다릅니다](PRIVACY.md#when-data-moves). 어떤 값을 승인할지는 검토자가 결정합니다. |
| 내보내기 | 검토 후 **Export Excel**을 선택합니다. | 검토를 마친 CNY 장부를 내보내며, 검증된 사용 월별 배분 내역이 있으면 함께 기록합니다. 청구 대상 월은 발행 월과 다를 수 있습니다. |

**Imported · View**를 선택하면 기존 장부 항목이 열립니다. 검토 대기 중에는 **Inbox**에, 승인 후에는 **Reviewed ledger**에 표시됩니다. 다운로드나 검증 중 오류가 발생하면 다시 시도할 수 있도록 새 행의 선택 상태가 유지됩니다.

사진이나 이미지만 있는 PDF는 데스크톱 받은편지함을 사용하세요. PDF 페이지에 포함된 텍스트가 충분하지 않으면 로컬 PaddleOCR이 실행됩니다. 휴대폰 카메라는 기기 자체의 문자 인식 기능을 사용합니다. 브라우저는 공식 청구서 목록 표를 직접 읽습니다.

## 휴대폰 연결하기

Billdesk를 실행하는 휴대폰과 워크스페이스 컴퓨터를 신뢰할 수 있는 동일한 네트워크에 연결합니다. 데스크톱에서 **Settings → Devices and sync → Manage phones**를 열고 연결할 구성원을 선택합니다. 휴대폰에서 **Connect to workbench → Scan to pair**를 선택합니다. QR 코드를 스캔하거나 휴대폰 갤러리에서 QR 코드 이미지를 선택합니다. 스캔과 수동 입력은 유효 시간이 5분인 동일한 일회용 초대를 사용합니다. 링크, 코드, QR 코드 이미지를 다른 사람에게 공개하지 마세요.

휴대폰 기본 카메라로 QR 코드를 스캔해 브라우저에서 열 수도 있습니다. 초대 링크를 복사하고 Billdesk를 열어 **Paste pairing link**를 탭한 다음 주소를 확인하고 연결을 확정합니다. 페이지를 여는 것만으로는 초대가 사용 처리되지 않습니다. 브라우저에 로컬 인증서 경고가 표시되면 인증서 지문을 확인하는 Billdesk 앱 안에서 스캔하세요. 네트워크를 변경한 뒤에는 새 초대에 현재 주소가 표시되도록 서비스를 다시 시작하세요.

페어링된 휴대폰은 새로 촬영한 원본과 OCR로 인식한 필드를 공유 받은편지함으로 전송합니다. 독립 실행형 받은편지함에서 오프라인으로 처음 작성한 청구서도 모바일 메뉴에서 선택해 전송할 수 있습니다. 휴대폰은 공유 받은편지함이 열려 있는 동안 변경 사항을 확인합니다. 공유 데이터베이스는 검토 내역의 버전과 파일 해시의 일치 여부를 확인합니다. 장부에서는 검토가 끝난 청구서를 원래 통화로 내보냅니다.

페어링된 휴대폰은 TLS, 인증서 고정, 폐기 가능한 기기 토큰을 사용합니다. 휴대폰의 접근 권한은 **Settings → Devices and sync**에서 취소합니다. 이미 다운로드한 원본은 휴대폰에 남습니다. 데이터베이스와 워크스페이스 식별 정보는 서비스 데이터 디렉터리에 저장됩니다. 다른 네트워크 어댑터를 선택하려면 서비스를 시작하기 전에 `BILLDESK_LAN_IP`를 해당 어댑터의 LAN IPv4 주소로 설정하세요.

## 기여하기

브랜치, 테스트, 풀 리퀘스트 관련 지침은 [기여 가이드](CONTRIBUTING.md)를 참고하세요. 가상의 예시를 사용하고 해당하는 [개발 단계의 검사](#개발-단계의-검사)를 실행하세요. 비공개 신고는 [SECURITY.md](SECURITY.md)의 절차를 따르세요. 유지관리자는 [소스 공개 가이드](docs/source-publication.md)와 [릴리스 체크리스트](docs/release-checklist.md)를 활용할 수 있습니다.

## 개발 단계의 검사

Python 의존 패키지를 설치한 후 저장소 루트에서 데스크톱 테스트 모음을 실행합니다. 청구서 브라우저 테스트에는 agent-browser와 Chrome 또는 Chromium이 사용됩니다. 초대 테스트는 Playwright의 Firefox에서 격리된 이메일 작성 창을 엽니다. 이 테스트를 포함하려면 `.venv/bin/python -m playwright install firefox`로 해당 브라우저를 설치하세요.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

`mobile/`에서 모바일 및 데스크톱용 Flutter 검사를 실행합니다.

```sh
flutter pub get
flutter analyze
flutter test
```

저장소 루트로 돌아가 임시 장부, 동적으로 할당된 임시 포트, 번들에 포함된 샘플을 사용해 격리된 환경에서 macOS 데스크톱 엔드 투 엔드 테스트를 실행합니다.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

선택 사항인 업그레이드 예행연습에는 별도의 `0.4.1` 앱 번들이 필요합니다. 아래 경로를 해당 번들의 실제 경로로 바꾸세요.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
