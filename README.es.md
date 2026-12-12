# Billdesk

[English](README.md) · [简体中文](README.zh-CN.md) · **Español** · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · [Français](README.fr.md) · [Deutsch](README.de.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

Billdesk es un entorno de trabajo para gestionar facturas que da prioridad al procesamiento y al almacenamiento locales. Con la aplicación de escritorio desarrollada en Flutter puedes importar, clasificar, revisar, vincular y exportar facturas y recibos. El servicio del espacio de trabajo guarda los originales, los campos extraídos y el historial de revisiones en una base de datos SQLite en el equipo donde se ejecuta. Puedes vincular un teléfono al servicio para fotografiar recibos e incorporarlos al mismo libro contable.

![Resumen de Billdesk con totales mensuales por empresa y categoría de gasto y la evolución de los últimos seis meses](docs/screenshots/overview-en.png)

*La aplicación de escritorio está disponible en inglés y chino simplificado. Las capturas muestran datos ficticios.*

<details>
<summary>Ver la bandeja de entrada y la revisión de facturas</summary>

![Dos documentos importados pendientes de revisión en la bandeja de entrada](docs/screenshots/inbox-en.png)

![Factura original junto a los campos extraídos para su revisión](docs/screenshots/review-en.png)

</details>

Empieza por la [guía de inicio rápido en chino para la aplicación de escritorio](docs/quickstart.zh-CN.md). Usa documentos ficticios la primera vez. Para ejecutar el servicio desde el código fuente, consulta la [configuración del servicio](#iniciar-el-servicio-compartido-desde-el-código-fuente). Para compartir un libro contable, consulta la [configuración de la red de la oficina](#abrir-el-espacio-de-trabajo-en-la-red-de-la-oficina).

**La versión preliminar [v0.5.0](CHANGELOG.md) del código fuente para la comunidad** corresponde a la [compilación 11](mobile/pubspec.yaml) y se distribuye bajo la [licencia Apache 2.0](LICENSE). Esta versión preliminar solo está disponible como código fuente. Para probarla en tu equipo, sigue las [instrucciones de compilación de la aplicación de escritorio](#compilar-y-empaquetar-en-macos) o [inicia el servicio](#iniciar-el-servicio-compartido-desde-el-código-fuente).

Lee [Datos y privacidad](PRIVACY.md) antes de conectar un proveedor o compartir un libro contable. Si sospechas que existe una vulnerabilidad, sigue el [procedimiento de notificación privada de problemas de seguridad](SECURITY.md). Para otros cambios, consulta [Cómo contribuir](CONTRIBUTING.md).

## Configuración de la aplicación de escritorio e idioma de la interfaz

Para abrir **Settings**, haz clic en el engranaje de la esquina superior derecha o pulsa **Command + ,** en macOS o **Ctrl + ,** en Windows y Linux. La interfaz de Billdesk solo está disponible en chino simplificado e inglés. En **General**, elige **Simplified Chinese** o **English** y selecciona **System**, **Light** o **Dark**. De forma predeterminada, la apariencia se adapta al sistema operativo. La aplicación de escritorio guarda estas preferencias en el equipo. El menú del globo terráqueo sigue disponible en la pantalla de inicio de sesión y en la bandeja de entrada del móvil.

En **Workspace connection** puedes probar una dirección local o de la oficina antes de cambiar de conexión. **About Billdesk** muestra la versión de la aplicación, el canal de actualizaciones y los textos de las licencias. Las compilaciones locales sin una fuente de actualizaciones muestran el estado del canal. Los administradores pueden gestionar **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox** e **Integrations**. El servicio lee las credenciales de Odoo de sus variables de entorno. La comprobación del estado de Odoo valida esa configuración localmente sin conectarse a Odoo.

Billdesk se inicia en chino simplificado. La página de invitación, la página de vinculación del teléfono y el espacio de trabajo web opcional cuentan con un selector de idioma. Cada aplicación y cada origen web en el navegador recuerdan su propia selección. Guarda los cambios antes de cambiar de idioma en el espacio de trabajo web, ya que se volverá a cargar la página actual.

La selección afecta a las etiquetas de la interfaz y a los mensajes del servicio que admiten traducción. Los documentos originales, el texto reconocido, los nombres de las empresas, los valores de clasificación guardados y los formatos de las hojas de cálculo se conservan sin cambios.

## Datos y copias de seguridad

De forma predeterminada, el servicio ejecutado desde el código fuente utiliza `data/`. La aplicación de escritorio empaquetada inicia su backend con `billdesk-workspace` en el directorio de soporte de la aplicación, salvo que se haya definido `BILLDESK_DATA`. El servicio habilita un punto de escucha HTTPS independiente para teléfonos en la interfaz de bucle local y en la dirección de red seleccionada, incluso cuando el acceso compartido en la oficina está desactivado.

El OCR de la aplicación de escritorio se ejecuta en el equipo que aloja el servicio. Si la función **AI fill** está activada y solicitas su uso, envía el texto reconocido de la factura al proveedor configurado. El servicio guarda la clave de IA y la contraseña del buzón en archivos locales `data/*.secret` en texto sin cifrar, con permisos POSIX `0600`. Restringe el acceso a la cuenta del servicio y a sus archivos.

En **Settings → Data and backups**, los administradores pueden crear instantáneas cifradas de SQLite y restaurar determinadas tablas del libro contable. Estas instantáneas excluyen los archivos de credenciales guardados por separado. Una copia del directorio completo puede contener a la vez la base de datos en uso, los secretos sin cifrar y la clave de las copias de seguridad. Consulta el [alcance de las copias de seguridad y la recuperación](PRIVACY.md#backup-and-recovery-boundaries).

## Recepción de facturas

Sube un PDF, una foto o el XML de una factura a la bandeja de entrada. El servicio lee directamente el texto incrustado en los PDF y los archivos XML compatibles, y utiliza OCR local para los documentos escaneados. Reconoce las facturas electrónicas de IVA de China continental, las facturas comerciales en inglés y los archivos UBL de facturas y notas de crédito conformes a Peppol BIS Billing 3. Los originales en formato OFD y los XML que no se reconocen siguen disponibles para su revisión. La compatibilidad con Peppol abarca la importación de archivos.

Antes de aprobar un gasto, revisa el total de la factura, la moneda y la fecha de emisión. Los importes pagados y los saldos se registran en campos distintos. Las fechas y monedas ambiguas requieren confirmación. Los presupuestos, las facturas proforma y las notas de crédito quedan fuera de los gastos ordinarios. Los originales PDF y XML que coinciden comparten un registro. Si hay discrepancias entre originales, se marcan para su revisión. El libro contable agrupa los totales por moneda e indica la moneda en cada fila exportada. La integración actual con Odoo para crear borradores de facturas de proveedor solo admite CNY.

### Asignación a clientes y clasificación

Un administrador puede añadir empresas clientes al espacio de trabajo compartido. Importa un archivo como de costumbre o selecciona un cliente antes de importarlo o capturarlo. Billdesk coteja los datos del comprador y del vendedor con el catálogo. Si coincide el comprador, la operación es una compra. Si coincide el vendedor, es una venta. Cuando hay varias identidades posibles o la coincidencia no concuerda con el cliente seleccionado, la operación pasa a revisión. La persona que revisa la factura puede consultar el motivo y elegir expresamente a quién pertenece.

Cada factura pertenece a un único titular y se clasifica como compra o venta. También tiene un tipo de documento y una categoría de gasto. Puede llevar, además, varias etiquetas de proyecto opcionales. Las etiquetas permiten agrupar las facturas sin dividir ni multiplicar su importe. Durante la revisión, un miembro puede optar por aplicar una regla basada en la combinación seleccionada de cliente, proveedor y palabra clave del concepto. La regla asigna la categoría y las etiquetas corregidas a las facturas posteriores que coincidan. Filtra la bandeja de entrada o el libro de facturas revisadas por estos criterios y exporta las facturas seleccionadas y aprobadas a CSV o Excel.

Las etiquetas de cliente son criterios de clasificación dentro del espacio de trabajo compartido existente. El acceso depende de la pertenencia al espacio de trabajo y de la vinculación de los dispositivos. Un administrador puede restringir el acceso de un miembro a empresas concretas (consulta **Members**). El conector de facturas de proveedor de Odoo solo acepta una factura clasificada si corresponde a una compra de la empresa configurada en Odoo.

## Estructura del repositorio

- El [servicio de escritorio](serve.py) proporciona la API local que comparten los clientes Flutter. Los recursos del servicio en `resources/` incluyen las traducciones, la página de vinculación del teléfono y la guía para invitar a miembros. El [entorno de trabajo web anterior](static/) es opcional.
- Los [scripts de las páginas de Alibaba Cloud](browser/aliyun/) leen las listas de facturas, sus detalles y los PDF en el navegador conectado.
- La [aplicación Flutter](mobile/) incluye el entorno de escritorio para macOS, Windows y Linux y los clientes móviles para Android e iOS. Cuando se incluyen facturas de ejemplo compartidas, se encuentran en `mobile/assets/samples/`.
- El [script de empaquetado para escritorio](scripts/package_desktop.py) incorpora el backend al paquete. El [script de verificación para macOS](scripts/verify_macos_app.py) prueba la aplicación empaquetada con datos temporales.

Excluye del archivo de código fuente los espacios de trabajo locales (`data/`), los pesos descargados de los modelos de OCR (`models/`) y las compilaciones empaquetadas (`releases/`).

## Licencia

Billdesk se distribuye bajo la [licencia Apache, versión 2.0](LICENSE). La fuente Barlow Condensed incluida en el paquete se distribuye bajo la [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt). Antes de distribuir una compilación, consulta los [avisos de terceros](THIRD_PARTY_NOTICES.md) para saber qué comprobaciones realizar sobre las dependencias, las bibliotecas nativas y los modelos.

## Entorno de escritorio en Flutter

La aplicación Flutter de `mobile/` abre el entorno de trabajo nativo de escritorio en macOS, Windows y Linux y conserva la bandeja de entrada móvil original en iOS y Android.

- **Autenticación.** La aplicación de escritorio utiliza sesiones de miembros (`/api/auth/*`, `billdesk_session`). Los teléfonos vinculados utilizan tokens de dispositivo independientes.
- **Ciclo de vida del backend.** Al iniciarse, la aplicación de escritorio comprueba la URL configurada para el espacio de trabajo (por defecto, `http://127.0.0.1:8876`, modificable mediante `BILLDESK_DESKTOP_URL` o el selector de espacios de trabajo de la aplicación). Si ya hay un servicio de Billdesk en ejecución, la aplicación lo reutiliza y nunca lo detiene al salir. En caso contrario, si la dirección es de bucle local, busca e inicia `serve.py` en el directorio `backend/` incluido en el paquete (o en la raíz del repositorio durante el desarrollo). Al salir, solo detiene el proceso hijo que ella misma inició.
- **Distribución local.** Los paquetes locales de escritorio vienen de forma predeterminada sin una fuente de actualizaciones en línea. Para ensayar actualizaciones firmadas en tu equipo con un par de claves de prueba desechables y una fuente local, utiliza `scripts/rehearse_local_update.py`.

### Modos de escritorio y de servicio compartido

| Instalación | Puesta en marcha | Qué muestra el navegador en la dirección del espacio de trabajo |
| --- | --- | --- |
| Aplicación de escritorio autónoma | Abre Billdesk. Inicia el servicio incluido y, la primera vez, lee su propio código de configuración. | Instrucciones de conexión desde la aplicación de escritorio y un botón para copiar las invitaciones a miembros |
| Servicio local o de oficina existente | Ejecuta `serve.py` por separado y conéctate desde la aplicación de escritorio. | El entorno de trabajo anterior si sus archivos están instalados, o la guía de invitación si se ha definido `BILLDESK_LEGACY_WEB=0` |
| Aplicación de escritorio compatible con el navegador | Añade `--legacy-web` a `scripts/package_desktop.py` al compilar. | El entorno de trabajo anterior, con inicio de sesión y activación desde el navegador |

Elige el paquete de compatibilidad para quienes aún dependen del navegador. El paquete predeterminado omite `static/`. Para volver a habilitar el entorno web, utiliza una compilación que contenga esos archivos y elimina `BILLDESK_LEGACY_WEB=0` del entorno del servicio. Aplica la configuración al proceso que ejecuta `serve.py`. Si la aplicación reutiliza un servicio existente, mantiene intacta su configuración. Conserva el mismo directorio de datos del espacio de trabajo al cambiar de modo.

El cambio conserva la API local, el punto de escucha HTTPS de la oficina, los permisos y el punto de escucha independiente para teléfonos. La cámara del teléfono sigue pudiendo abrir la página de vinculación. Durante el desarrollo, `BILLDESK_AUTOSTART=0` limita la aplicación de escritorio al uso de servicios ya iniciados.

Los nuevos flujos de trabajo se desarrollan en Flutter. Durante la transición, mantén el entorno anterior para garantizar la compatibilidad y aplicar correcciones de seguridad. La revisión en la aplicación de escritorio abarca los datos del comprador y del proveedor, los identificadores fiscales, el tipo de documento, el subtotal, el importe pagado, el saldo y las seis categorías de gasto. La revisión por lotes permite confirmar cada empresa por separado y utilizar la lista compartida de tipos de factura. El selector de archivos de escritorio admite varios archivos. Antes de retirar el entorno web, queda por comprobar cómo se resuelven las diferencias con el navegador al arrastrar y soltar archivos y al consultar varios originales en la misma vista.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### Compilar y empaquetar en macOS

Para compilar localmente en un Mac con Apple Silicon, completa primero la [configuración desde el código fuente](#iniciar-el-servicio-compartido-desde-el-código-fuente) para crear `.venv` y descargar los modelos. Instala Flutter, Xcode, `uv` y una versión autónoma de Python 3.11 que puedas trasladar a otro directorio (`uv python install 3.11 --python-preference only-managed`). Ejecuta los comandos desde la raíz del repositorio y comprueba que la ruta de destino `releases/macos/Billdesk.app` esté libre. Antes de redistribuir el paquete local resultante, es necesario [revisar las bibliotecas nativas y los modelos](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview).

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

`--macos-pkg` también crea un paquete local para el instalador de macOS con destino en `/Applications/Billdesk.app`. Solo se incluye el paquete de la aplicación para su instalación. El instalador está sin firmar y la aplicación lleva una firma ad hoc local. Omite esta opción para generar únicamente la aplicación.

Reserva esta compilación para uso local. El proceso independiente de distribución para macOS utiliza `--public-opencv` con un entorno de ejecución congelado. Consulta la [lista de comprobación para publicar versiones](docs/release-checklist.md#macos-apple-silicon-installer) para conocer los pasos de inventario, revisión de licencias y verificación.

El intérprete incluido se encuentra en `Contents/Resources/backend/runtime/bin/`. Verifica la firma y el arranque de la aplicación en el sistema de destino. Durante el desarrollo puedes sustituir las rutas detectadas automáticamente mediante `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS` o `BILLDESK_DATA`.

### Compilaciones autónomas para Windows y Linux

Compila en el sistema operativo de destino con Flutter y `uv`. Desde la raíz del repositorio, ejecuta `uv python install 3.11` para obtener un intérprete autónomo. Prepara el directorio `models/` con el [script de configuración de modelos](setup_models.py). Las opciones `--build-runtime --models models` incluyen Python y los modelos de OCR sin conexión en el paquete de escritorio. Verifica cada compilación por separado en su plataforma de destino antes de distribuirla.

- **Windows x64.** Instala Visual Studio con la carga de trabajo Desktop development with C++ y CMake. Ejecuta estos comandos en PowerShell.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Comprueba el instalador nativo o el paquete, así como el inicio y el cierre del backend en Windows.

- **Linux.** Instala los archivos de cabecera de desarrollo de GTK 3 (`libgtk-3-dev`), Clang, CMake, Ninja y `pkg-config`. En ARM64, el empaquetador añade una fuente de paquetes wheel de PaddlePaddle para CPU destinada al entorno de ejecución integrado.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (En equipos Linux con ARM64, sustituye `x64` por `arm64`.)

## Iniciar el servicio compartido desde el código fuente

Para ejecutar el servicio por separado durante el desarrollo o en una instalación de oficina, utiliza Python 3.11. Los siguientes comandos utilizan un intérprete de comandos POSIX. Durante la instalación se descargan las dependencias y los modelos de detección y reconocimiento de PP-OCRv5.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

Inicia el servicio desde la raíz del repositorio. Para el desarrollo, elige un directorio desechable para `BILLDESK_DATA`, establece `BILLDESK_LAN_IP=127.0.0.1` y comprueba que los puertos estén libres.

```sh
.venv/bin/python serve.py
```

Abre la aplicación de escritorio de Flutter. Para conectarte a otra estación de trabajo por HTTPS, utiliza **Connection settings** en la pantalla de inicio de sesión. Si has iniciado el servicio por separado, copia el código de configuración de `bootstrap.token` en el directorio de datos del servicio y crea la cuenta de administrador con una dirección de correo corporativo y una contraseña. La aplicación de escritorio solo rellena este campo automáticamente si ella misma inició el servicio local. Mantén el código en privado. El servicio lo elimina al finalizar la configuración.

El dominio del correo del administrador es el dominio del espacio de trabajo. En **Members**, introduce la dirección de correo corporativo de un compañero y selecciona **Invite from my work email** para abrir un borrador en tu aplicación de correo predeterminada. El destinatario, el asunto y el enlace de activación de un solo uso se rellenan automáticamente. Selecciona tu cuenta corporativa como remitente y envía el mensaje. Si utilizas correo web y no tienes una aplicación de correo predeterminada, puedes copiar el mensaje en el correo web. El envío de esta invitación no requiere configurar SMTP en Billdesk.

La invitación caduca a las 72 horas. En la pantalla de inicio de sesión de la aplicación de escritorio, utiliza **Connection settings** para seleccionar la dirección del espacio de trabajo indicada en la invitación. Elige **Activate with link**, pega el enlace completo, comprueba la dirección de correo y establece una contraseña. La aplicación comprueba la dirección del espacio de trabajo antes de enviar el token. Al desactivar a un miembro, se revocan sus sesiones en el espacio de trabajo. Los teléfonos vinculados a ese miembro también pierden el acceso. Gestiona las credenciales independientes de los dispositivos en **Settings → Devices and sync**.

En **Members**, utiliza **Assigned entities** para controlar el acceso. La opción predeterminada es **All entities**. Elige **Selected entities** para restringir el acceso a determinadas empresas y, si lo deseas, activa **Allow access to unassigned invoices**. Estas restricciones se aplican a la cola de revisión, las exportaciones, los resúmenes mensuales, el estado de Odoo y el registro del buzón. Los archivos subidos que se asignen a otra empresa permanecen en el espacio de trabajo a disposición de los compañeros autorizados. Los administradores tienen acceso completo. Al fusionar un cliente con otro, sus permisos de acceso se transfieren al cliente de destino. Al eliminar un cliente, se eliminan sus permisos.

Un teléfono vinculado hereda los permisos del miembro al que está asociado. Un teléfono vinculado con el sistema anterior y sin un miembro asociado conserva un amplio acceso de lectura y puede subir archivos y guardar borradores, pero no aprobarlos. Asígnalo a un miembro o revoca su acceso en **Settings → Devices and sync**.

Tras iniciar sesión, selecciona archivos PDF o imágenes desde la bandeja de entrada. Revisa los campos junto a cada original y aprueba la factura para incluirla en la exportación a Excel. Utiliza recibos ficticios para las pruebas. El tamaño máximo por archivo es de 20 MB. En la aplicación de escritorio, los PDF pueden tener hasta 25 páginas. El texto incrustado en los PDF se lee localmente. Para los documentos escaneados y las fotos se utilizan los modelos locales de PaddleOCR.

### Abrir el espacio de trabajo en la red de la oficina

Para compartir un libro contable con otros clientes de escritorio, configura un nombre DNS interno para el equipo que aloja el servicio y un certificado TLS en el que confíen los demás equipos. Tus compañeros deben introducir la dirección HTTPS de la oficina en **Connection settings** en la aplicación de escritorio. Sustituye el nombre de host y las rutas de los certificados del ejemplo siguiente.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

El servicio escucha en el adaptador de red local seleccionado y en el puerto indicado en `BILLDESK_WEB_ORIGIN`. Si el equipo tiene varios adaptadores, asigna a `BILLDESK_LAN_IP` la dirección de la interfaz de la oficina. Permite el acceso a ese puerto desde la red de la oficina. La API de escritorio en la interfaz de bucle local y el punto de escucha para teléfonos utilizan puertos distintos. Usa la URL de la oficina en las invitaciones a tus compañeros.

## Borradores de facturas de proveedor en Odoo 18

Un miembro que haya iniciado sesión en el espacio de trabajo puede enviar una factura aprobada en CNY a una instalación de Odoo 18 Community alojada en infraestructura propia. Cada envío genera un único borrador de factura de proveedor (`account.move`, `in_invoice`). El conector lee los datos maestros existentes y crea ese borrador. No contabiliza, modifica ni elimina facturas, ni crea empresas, proveedores, impuestos, cuentas o diarios. Esta API no está disponible en los teléfonos vinculados.

Prueba el [conector](odoo_vendor_bills.py) con una base de datos desechable de Odoo antes de utilizarlo con registros contables. Si se pierde una respuesta, comprueba el borrador existente y el estado del envío antes de volver a intentarlo.

### Límites

- El destino es una instalación propia de Odoo 18 Community a la que se accede por XML-RPC. La URL debe apuntar a la raíz del sitio. El conector llama a `/xmlrpc/2/common` y `/xmlrpc/2/object`. Quedan fuera del alcance Odoo Online y otras versiones principales.
- El conector admite un único impuesto porcentual no incluido en el precio. Redondea al múltiplo de 0.01 más cercano y, en caso de empate, al de mayor valor absoluto. Para un importe neto de 100.00 al 6%, el impuesto es de 6.00 y el total de 106.00. Una vez creado el borrador, el conector vuelve a leerlo y exige que los importes coincidan.
- Se rechazan los impuestos incluidos en el precio, agrupados, compuestos, fijos, por división o repartidos. Tampoco se admite dejar el impuesto en blanco. Antes de enviar, introduce `0.00` o el importe conocido del impuesto. Si introduces expresamente `0.00`, se crea una línea sin impuesto.
- La moneda de la empresa debe ser CNY, estar activa y tener un redondeo de 0.01. El proveedor debe existir con ese nombre exacto, estar registrado como proveedor y no tener asignada ninguna posición fiscal.
- Si hay más de un diario de compras, debes definir `BILLDESK_ODOO_PURCHASE_JOURNAL`. Si hay más de ocho impuestos de compra, debes asignar a `BILLDESK_ODOO_PURCHASE_TAX` el nombre exacto de un único impuesto.
- En los reenvíos, el conector comprueba el marcador de Billdesk y el identificador de Odoo guardado. También comprueba si ya existe una factura del mismo proveedor con el mismo número de factura. Revisa los conflictos y los cambios remotos en Odoo. La contabilización sigue siendo manual.

### Acceso

Utiliza una cuenta de usuario de Odoo ya existente en la empresa de destino y dedicada a esta integración. El usuario debe poder consultar la empresa, la moneda CNY, el proveedor, la cuenta de gastos, el diario de compras, el impuesto de compra y las líneas de reparto del impuesto de la factura. También debe poder crear un borrador de factura de proveedor. Guarda la clave de API de ese usuario únicamente en el entorno del proceso del servidor.

Las siguientes rutas de Billdesk requieren una sesión de miembro.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` consulta el estado. Admite hasta 200 identificadores.
- `POST /api/odoo/vendor-bills` con `{"doc_ids": [1, 2]}` envía borradores. Admite hasta 10 identificadores.

### Entorno

Define estas variables en el proceso que ejecuta `serve.py`. El ejemplo utiliza valores de muestra. Proporciona la clave de API mediante la configuración protegida del proceso. HTTPS es obligatorio salvo en direcciones de bucle local (`http://127.0.0.1:8069`, `http://localhost` o `http://[::1]:8069`). No incluyas en la URL un usuario, una clave, una cadena de consulta ni la ruta `/xmlrpc`. El tiempo de espera es opcional y puede ser de 3 a 30 segundos. El valor predeterminado es de 15 segundos.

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

Puedes omitir `BILLDESK_ODOO_PURCHASE_TAX` y `BILLDESK_ODOO_PURCHASE_JOURNAL` si en Odoo hay un solo impuesto de compra que cumpla los criterios y un solo diario de compras.

### Enviar un borrador

1. En Odoo, confirma la empresa, la moneda CNY, el proveedor, la cuenta de gastos, el diario de compras y un único impuesto porcentual no incluido en el precio.
2. En Billdesk, comprueba el proveedor, el número de factura, la fecha, la descripción, el importe bruto y el impuesto antes de aprobar la factura en CNY. Si has confirmado que el impuesto es cero, introduce el cero expresamente.
3. Cierra Billdesk si está ejecutando un backend local que la propia aplicación ha iniciado.
4. Exporta las variables e inicia `serve.py`. A continuación, abre Billdesk. La aplicación reutiliza `http://127.0.0.1:8876` y no detiene ese proceso al salir.
5. Realiza el envío desde una sesión de miembro. Si se pierde la respuesta, coteja el borrador de Odoo con la factura antes de volver a intentarlo. Revisa y contabiliza el borrador en Odoo.

### Backend empaquetado

Cuando la aplicación de escritorio inicia un backend, le copia el entorno de su propio proceso y añade `BILLDESK_DATA`, los puertos y las rutas de caché. Si la aplicación se abre desde Finder o el menú Inicio, es posible que no disponga de las variables exportadas en una terminal. Es preferible ejecutar `serve.py` por separado como se indica arriba, para que la aplicación reutilice un proceso que ya tenga las variables de Odoo.

Configura ese proceso para que utilice el mismo libro contable. La aplicación empaquetada utiliza `BILLDESK_DATA` si se ha definido. En caso contrario, utiliza `billdesk-workspace` en el directorio de soporte de la aplicación. Si ejecutas el código fuente desde una copia local del repositorio, se utiliza `data/` junto a `serve.py`.

Para iniciar manualmente el backend incluido en el paquete, utiliza el intérprete de tu plataforma y establece como directorio de trabajo la carpeta `backend` del paquete.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

Primero exporta las mismas variables `BILLDESK_ODOO_*` y asigna a `BILLDESK_DATA` el directorio del espacio de trabajo existente. No guardes secretos en el paquete de la aplicación.

Comprueba el conector desde una copia local del repositorio.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## Orígenes de las facturas

Abre **Sources** en el espacio de trabajo de escritorio. En **Online platforms**, elige **Alibaba Cloud** o **Mail intake**. En **Files and devices**, utiliza **Intake folder** o **Local files**. Los administradores también pueden vincular un teléfono. En la bandeja de entrada y en el libro de facturas revisadas, **All sources** permite filtrar por el origen de importación registrado en cada documento.

El [catálogo de orígenes de Flutter](mobile/lib/desktop/desktop_sources.dart) enumera las integraciones de escritorio. En el entorno de trabajo web anterior, el [catálogo de orígenes](static/sources.js) registra cada panel en `#sources/<key>`. Cada proveedor en línea que se añade aporta su propio panel y controlador para gestionar el inicio de sesión, la consulta de la lista y la descarga. El controlador recibe `setActive(true)` cuando el usuario abre ese origen y `setActive(false)` cuando sale de él. Las opciones de subida de archivos y vinculación invocan directamente las acciones ya disponibles en el espacio de trabajo.

## Carpeta fija de entrega de facturas

Abre **Intake folder** para ver o copiar la ruta exacta de la carpeta dentro del directorio de datos del servicio. El sistema que genera los archivos puede entregar un PDF, XML, OFD o ZIP una vez terminada su creación. Para realizar la entrega en una operación atómica, ejecuta el siguiente comando en el equipo que aloja el servicio.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

La herramienta de publicación prepara el archivo de forma privada y solo hace visible el nombre definitivo cuando ha terminado de escribirlo. Si el nombre ya existe, comprueba que los contenidos coincidan. La aplicación de escritorio comprueba este directorio mientras la pestaña correspondiente está visible. Selecciona los originales que quieras y haz clic en **Import selected** para enviarlos a revisión. Los originales permanecen en la carpeta de entrega. La lista de Alibaba Cloud también ofrece **Export to intake folder** para los originales seleccionados. Cuando las líneas de pedido visibles en el sistema oficial cubren la totalidad de la factura, esta acción empaqueta el PDF junto con el desglose mensual de los importes de esas líneas.

El límite por PDF es de 20 MB. Los ZIP pueden contener hasta 80 MB de datos descomprimidos. Opcionalmente, puedes incluir en la raíz del ZIP un archivo CSV en UTF-8 con el desglose de los importes facturados por período. Utiliza el nombre de archivo y los encabezados exactos definidos por `MANIFEST` y `COLUMNS` en [invoice_drop.py](invoice_drop.py). Cada fila hace referencia a una factura del ZIP. El emisor, la fecha de emisión y el importe bruto deben coincidir con los del PDF. Los períodos de facturación que falten quedarán como desconocidos. Los desgloses verificados aparecen en la vista detallada de revisión y en una hoja de cálculo aparte al exportar las facturas aprobadas.

## Seleccionar facturas de Alibaba Cloud

Instala `agent-browser` y Chrome o Chromium en el equipo que aloja el servicio. En la aplicación de escritorio de Flutter, selecciona **Sources → Alibaba Cloud** para abrir la lista de facturas. El navegador mantiene abierta la sesión de Alibaba Cloud. Para realizar búsquedas locales por mes u obtener sugerencias de revisión locales, ejecuta Ollama con `qwen3:4b` en el equipo que aloja el servicio.

### Importar facturas emitidas

Primero solicita la emisión en la consola de Alibaba Cloud. Billdesk utiliza la sesión abierta en la consola para recuperar los originales emitidos.

| Etapa | Acción del operador | Qué hace el espacio de trabajo |
| --- | --- | --- |
| Conexión | Elige **Connect to Alibaba Cloud**. Si se te solicita, inicia sesión con la cuenta correcta y completa la verificación en la ventana oficial de Chrome. | Detecta el regreso tras el inicio de sesión y carga la lista una sola vez. Los cambios de página y las consultas de detalles se realizan en pestañas en segundo plano. |
| Búsqueda | Recorre las páginas o introduce un único mes de emisión mediante **Search with local Qwen**. | Lee la tabla oficial y sus detalles mediante scripts del navegador. La búsqueda por mes envía el texto de búsqueda y el contexto del calendario a la instancia local de Qwen. El espacio de trabajo utiliza el mes natural devuelto para filtrar las fechas de emisión verificadas en todas las páginas. |
| Selección y entrega | Marca las filas que quieras. Elige **Import selected** para enviarlas a la bandeja de revisión o **Export to intake folder** para dejar los originales preparados para más adelante. | Recupera y verifica los PDF seleccionados. Para importar los archivos preparados, abre **Intake folder** y elige **Import selected** cuando quieras continuar. En la importación directa, **Invoice record only** guarda el registro visible y una captura de pantalla del origen. |
| Revisión | Abre **Inbox**, coteja los campos con el original y elige **Confirm review**. | El servicio comprueba el texto y los importes localmente. Las sugerencias locales y la función opcional **AI fill**, que utiliza un proveedor, tienen [flujos de datos diferentes](PRIVACY.md#when-data-moves). Quien revisa la factura decide qué valores aprobar. |
| Exportación | Elige **Export Excel** tras la revisión. | Genera el libro de facturas revisadas en CNY y, cuando están disponibles, los desgloses verificados por mes de consumo. Una factura puede corresponder a un mes distinto al de su fecha de emisión. |

**Imported · View** abre el registro existente en el libro contable. El registro aparece en **Inbox** mientras está pendiente de revisión y en **Reviewed ledger** una vez aprobado. Si falla la descarga o la verificación de una fila nueva, la fila permanece seleccionada para que puedas volver a intentarlo.

Para una foto o un PDF que solo contenga imágenes, utiliza la bandeja de entrada de la aplicación de escritorio. Si una página no tiene suficiente texto incrustado, se activa PaddleOCR localmente. La cámara del teléfono utiliza el reconocimiento de texto del propio dispositivo. El navegador lee directamente la tabla oficial de facturas.

## Conectar el teléfono

Conecta el teléfono que ejecuta Billdesk y el equipo del espacio de trabajo a la misma red de confianza. En la aplicación de escritorio, abre **Settings → Devices and sync → Manage phones** y selecciona el miembro al que quieras vincular el teléfono. En el teléfono, elige **Connect to workbench → Scan to pair**. Escanea el código QR o selecciona su imagen en la galería del teléfono. El escaneo y la introducción manual utilizan la misma invitación de un solo uso, válida durante cinco minutos. Mantén en privado el enlace, el código y la imagen del QR.

La cámara del sistema también permite abrir el código QR en un navegador. Copia la invitación, abre Billdesk, toca **Paste pairing link**, comprueba la dirección y confirma. Abrir la página no consume la invitación. Si el navegador muestra una advertencia sobre el certificado local, escanea el código desde Billdesk, que comprueba la huella digital del certificado. Reinicia el servicio después de cambiar de red para que las nuevas invitaciones muestren su dirección actual.

Un teléfono vinculado envía los originales recién capturados y los campos obtenidos mediante OCR a la bandeja de entrada compartida. Desde el menú de la aplicación móvil puedes seleccionar para su envío las facturas creadas inicialmente sin conexión en la bandeja de entrada independiente. El teléfono busca cambios mientras la bandeja de entrada compartida está abierta. La base de datos compartida comprueba las versiones de las revisiones y las coincidencias entre los hashes de los archivos. El libro contable exporta las facturas revisadas en sus monedas originales.

Los teléfonos vinculados utilizan TLS, fijación de certificados y un token de dispositivo revocable. Para revocar el acceso de un teléfono, ve a **Settings → Devices and sync**. Los originales ya descargados permanecen en el teléfono. La base de datos y la identidad del espacio de trabajo se guardan en el directorio de datos del servicio. Para seleccionar otro adaptador de red, asigna su dirección IPv4 de la red local a `BILLDESK_LAN_IP` antes de iniciar el servicio.

## Cómo contribuir

Consulta la [guía de contribución](CONTRIBUTING.md) para conocer las pautas sobre ramas, pruebas y solicitudes de incorporación de cambios. Utiliza ejemplos ficticios y realiza las [comprobaciones de desarrollo](#comprobaciones-de-desarrollo) pertinentes. Para enviar informes privados, sigue las instrucciones de [SECURITY.md](SECURITY.md). Quienes mantienen el proyecto pueden consultar la [guía de publicación del código fuente](docs/source-publication.md) y la [lista de comprobación para publicar versiones](docs/release-checklist.md).

## Comprobaciones de desarrollo

Tras instalar las dependencias de Python, ejecuta el conjunto de pruebas de escritorio desde la raíz del repositorio. Las pruebas del navegador de facturas utilizan agent-browser y Chrome o Chromium. La prueba de invitación abre un editor de correo electrónico aislado en Firefox mediante Playwright. Para incluir esta prueba, instala ese navegador con `.venv/bin/python -m playwright install firefox`.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

Ejecuta las comprobaciones de Flutter para móviles y escritorio desde `mobile/`.

```sh
flutter pub get
flutter analyze
flutter test
```

Vuelve a la raíz del repositorio y ejecuta las pruebas aisladas de extremo a extremo de la aplicación de escritorio para macOS con libros contables temporales, puertos efímeros y los ejemplos incluidos en el paquete.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

El ensayo opcional de actualización requiere un paquete independiente de la versión `0.4.1` de la aplicación. Sustituye la ruta del ejemplo por la de ese paquete.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
