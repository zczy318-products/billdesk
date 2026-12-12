# Billdesk

[English](README.md) · [简体中文](README.zh-CN.md) · [Español](README.es.md) · [العربية](README.ar.md) · **Português (Brasil)** · [Français](README.fr.md) · [Deutsch](README.de.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

O Billdesk é um ambiente de trabalho para gerenciar faturas que prioriza o processamento e o armazenamento locais. Use o aplicativo de desktop desenvolvido em Flutter para importar, classificar, revisar, vincular e exportar faturas e recibos. O serviço do espaço de trabalho armazena os originais, os campos extraídos e o histórico de revisões em um banco de dados SQLite no computador em que o serviço é executado. É possível parear um celular com o serviço para fotografar recibos e registrá-los no mesmo livro contábil.

![Visão geral do Billdesk com totais mensais por empresa e categoria de despesa e a evolução nos últimos seis meses](docs/screenshots/overview-en.png)

*O aplicativo de desktop está disponível em inglês e chinês simplificado. As capturas de tela usam dados fictícios.*

<details>
<summary>Ver a caixa de entrada e a revisão de faturas</summary>

![Dois documentos importados aguardando revisão na caixa de entrada](docs/screenshots/inbox-en.png)

![Fatura original ao lado dos campos extraídos para revisão](docs/screenshots/review-en.png)

</details>

Comece pelo [guia de início rápido do aplicativo de desktop em chinês](docs/quickstart.zh-CN.md). Na primeira execução, use documentos fictícios. Para executar o serviço a partir do código-fonte, consulte a [configuração do serviço](#iniciar-o-serviço-compartilhado-a-partir-do-código-fonte). Para compartilhar um livro contábil, consulte a [configuração da rede do escritório](#abrir-o-espaço-de-trabalho-na-rede-do-escritório).

**A prévia [v0.5.0](CHANGELOG.md) do código-fonte para a comunidade** corresponde à [compilação 11](mobile/pubspec.yaml) e é distribuída sob a [licença Apache 2.0](LICENSE). Esta prévia está disponível apenas em código-fonte. Para testá-la localmente, siga as [instruções de compilação do aplicativo de desktop](#compilar-e-empacotar-no-macos) ou [inicie o serviço](#iniciar-o-serviço-compartilhado-a-partir-do-código-fonte).

Leia [Dados e privacidade](PRIVACY.md) antes de conectar um provedor ou compartilhar um livro contábil. Se suspeitar de uma vulnerabilidade, siga as orientações para [relatar problemas de segurança em caráter privado](SECURITY.md). Para outras alterações, consulte [Como contribuir](CONTRIBUTING.md).

## Configurações do aplicativo de desktop e idioma da interface

Para abrir **Settings**, clique na engrenagem no canto superior direito ou pressione **Command + ,** no macOS ou **Ctrl + ,** no Windows e no Linux. A interface do Billdesk está disponível apenas em chinês simplificado e inglês. Em **General**, escolha **Simplified Chinese** ou **English** e selecione **System**, **Light** ou **Dark**. Por padrão, a aparência acompanha a do sistema operacional. O aplicativo de desktop salva essas preferências localmente. O menu com o ícone de globo continua disponível na tela de login e na caixa de entrada do celular.

Em **Workspace connection**, você pode testar um endereço local ou do escritório antes de mudar de conexão. **About Billdesk** mostra a versão do aplicativo, o canal de atualizações e os textos das licenças. As compilações locais sem um feed de atualizações exibem o status do canal. Os administradores podem gerenciar **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox** e **Integrations**. O serviço lê as credenciais do Odoo nas variáveis de ambiente. A verificação de status do Odoo valida essas configurações localmente, sem se conectar ao Odoo.

O Billdesk inicia em chinês simplificado. A página de convite, a página de pareamento do celular e o espaço de trabalho opcional na web oferecem um seletor de idioma. Cada aplicativo e cada origem no navegador guardam sua própria escolha. Salve as alterações antes de mudar o idioma no espaço de trabalho na web, pois a página atual será recarregada.

A escolha afeta os rótulos da interface e as mensagens do serviço que têm tradução disponível. Os documentos originais, o texto reconhecido, os nomes das empresas, os valores de classificação salvos e os formatos das planilhas permanecem inalterados.

## Dados e backups

Por padrão, o serviço executado a partir do código-fonte usa `data/`. O aplicativo de desktop empacotado inicia o backend com `billdesk-workspace` no diretório de suporte do aplicativo, a menos que `BILLDESK_DATA` esteja definida. Mesmo quando o compartilhamento no escritório está desativado, o serviço abre um ponto de escuta HTTPS separado para celulares na interface de loopback e no endereço de rede selecionado.

O OCR do aplicativo de desktop é executado no computador que hospeda o serviço. Quando a função **AI fill** está habilitada e você solicita o preenchimento, ela envia o texto reconhecido da fatura ao provedor configurado. O serviço salva a chave de IA e a senha da caixa de e-mail em arquivos locais `data/*.secret` em texto simples, com permissões POSIX `0600`. Restrinja o acesso à conta do serviço e aos arquivos dessa conta.

Em **Settings → Data and backups**, os administradores podem criar snapshots criptografados do SQLite e restaurar tabelas específicas do livro contábil. Esses snapshots excluem os arquivos de credenciais armazenados separadamente. Uma cópia do diretório inteiro pode reunir o banco de dados em uso, os segredos em texto simples e a chave de backup. Consulte o [escopo do backup e da recuperação](PRIVACY.md#backup-and-recovery-boundaries).

## Recebimento de faturas

Envie um PDF, uma foto ou o XML de uma fatura para a caixa de entrada. O serviço lê diretamente o texto incorporado aos PDFs e os arquivos XML compatíveis e usa OCR local para documentos digitalizados. Ele reconhece faturas eletrônicas de IVA da China continental, faturas comerciais em inglês e arquivos UBL de faturas e notas de crédito no padrão Peppol BIS Billing 3. Os originais em OFD e os arquivos XML não reconhecidos continuam disponíveis para revisão. O suporte ao Peppol abrange a importação de arquivos.

Antes de aprovar uma despesa, confira o total da fatura, a moeda e a data de emissão. Os valores pagos e os saldos ficam em campos separados. Datas e moedas ambíguas precisam de confirmação. Orçamentos, faturas pro forma e notas de crédito ficam de fora das despesas comuns. Os originais em PDF e XML que correspondem à mesma fatura compartilham um registro. O sistema sinaliza divergências entre originais para revisão. O livro contábil agrupa os totais por moeda e informa a moeda em cada linha exportada. A integração atual com o Odoo para criar rascunhos de faturas de fornecedores aceita apenas CNY.

### Atribuição a clientes e classificação

Um administrador pode adicionar empresas clientes ao espaço de trabalho compartilhado. Importe o arquivo como de costume ou escolha um cliente antes de importar ou capturar o documento. O Billdesk compara os dados do comprador e do vendedor com o catálogo. A correspondência com o comprador indica uma compra e a correspondência com o vendedor indica uma venda. Quando há mais de uma identificação possível ou a identificação diverge do cliente selecionado, a fatura segue para revisão. Quem faz a revisão pode consultar o motivo e escolher explicitamente a quem a fatura pertence.

Cada fatura pertence a um único titular e é classificada como compra ou venda. Ela tem um tipo de documento e uma categoria de despesa e pode receber várias etiquetas de projeto opcionais. As etiquetas permitem agrupar as faturas sem dividir nem multiplicar o valor de cada uma. Durante a revisão, um membro pode optar por aplicar uma regra para a combinação selecionada de cliente, fornecedor e palavra-chave do item. A regra atribui a categoria e as etiquetas corrigidas às próximas faturas que atenderem aos mesmos critérios. Filtre a caixa de entrada ou o livro de faturas revisadas por essas dimensões e exporte a seleção de faturas aprovadas para CSV ou Excel.

As etiquetas de cliente são dimensões de classificação dentro do espaço de trabalho compartilhado já existente. O acesso depende da participação no espaço de trabalho e do pareamento dos dispositivos. Um administrador pode limitar o acesso de um membro a empresas específicas (consulte **Members**). O conector de faturas de fornecedores do Odoo só aceita uma fatura classificada se ela corresponder a uma compra da empresa configurada no Odoo.

## Estrutura do repositório

- O [serviço de desktop](serve.py) fornece a API local compartilhada pelos clientes Flutter. Os recursos do serviço em `resources/` incluem as traduções, a página de pareamento do celular e o guia de convites para membros. O [ambiente de trabalho web legado](static/) é opcional.
- Os [scripts das páginas da Alibaba Cloud](browser/aliyun/) leem as listas de faturas, os detalhes e os PDFs no navegador conectado.
- O [aplicativo Flutter](mobile/) inclui o ambiente de desktop para macOS, Windows e Linux e os clientes móveis para Android e iOS. Quando incluídas, as faturas de exemplo compartilhadas ficam em `mobile/assets/samples/`.
- O [script de empacotamento para desktop](scripts/package_desktop.py) inclui o backend no pacote. O [script de verificação para macOS](scripts/verify_macos_app.py) testa o aplicativo empacotado com dados temporários.

Mantenha os espaços de trabalho locais (`data/`), os pesos baixados dos modelos de OCR (`models/`) e as compilações empacotadas (`releases/`) fora do arquivo de distribuição do código-fonte.

## Licença

O Billdesk é distribuído sob a [licença Apache, versão 2.0](LICENSE). A fonte Barlow Condensed incluída no pacote usa a [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt). Antes de distribuir uma compilação, consulte os [avisos de terceiros](THIRD_PARTY_NOTICES.md) para saber quais verificações fazer nas dependências, nas bibliotecas nativas e nos modelos.

## Ambiente de desktop em Flutter

O aplicativo Flutter em `mobile/` abre o ambiente de trabalho nativo de desktop no macOS, no Windows e no Linux e mantém a caixa de entrada móvel original no iOS e no Android.

- **Autenticação.** O aplicativo de desktop usa sessões de membros (`/api/auth/*`, `billdesk_session`). Os celulares pareados usam tokens de dispositivo separados.
- **Ciclo de vida do backend.** Ao iniciar, o aplicativo de desktop verifica a URL configurada para o espaço de trabalho (por padrão, `http://127.0.0.1:8876`, que pode ser alterada com `BILLDESK_DESKTOP_URL` ou pelo seletor de espaços de trabalho do aplicativo). Se já houver um serviço do Billdesk em execução, o aplicativo o reutiliza e nunca o encerra ao sair. Caso contrário, se o destino for um endereço de loopback, o aplicativo localiza e inicia `serve.py` no diretório `backend/` incluído no pacote (ou na raiz do repositório durante o desenvolvimento). Ao sair, encerra apenas o processo filho que ele próprio iniciou.
- **Distribuição local.** Por padrão, os pacotes locais de desktop vêm sem um feed de atualizações online. Para simular atualizações assinadas localmente com um par de chaves de teste descartáveis e um feed local, use `scripts/rehearse_local_update.py`.

### Modos de desktop e de serviço compartilhado

| Instalação | Inicialização | O que o navegador exibe no endereço do espaço de trabalho |
| --- | --- | --- |
| Aplicativo de desktop autônomo | Abra o Billdesk. Ele inicia o serviço incluído no pacote e, na primeira execução, lê seu próprio código de configuração. | Instruções de conexão pelo aplicativo de desktop e um botão para copiar convites para membros |
| Serviço local ou do escritório já existente | Execute `serve.py` separadamente e conecte-se pelo aplicativo de desktop. | O ambiente legado quando os arquivos correspondentes estão instalados ou o guia de convite quando `BILLDESK_LEGACY_WEB=0` está definida |
| Aplicativo de desktop com suporte ao navegador | Adicione `--legacy-web` a `scripts/package_desktop.py` durante a compilação. | O ambiente legado, com login e ativação pelo navegador |

Escolha o pacote de compatibilidade para quem ainda depende do navegador. O pacote padrão não inclui `static/`. Para reativar o ambiente web, use uma compilação que contenha esses arquivos e remova `BILLDESK_LEGACY_WEB=0` do ambiente do serviço. Aplique a configuração ao processo que executa `serve.py`. Quando o aplicativo reutiliza um serviço existente, preserva a configuração desse serviço. Mantenha o mesmo diretório de dados do espaço de trabalho ao mudar de modo.

A mudança preserva a API local, o ponto de escuta HTTPS do escritório, as permissões e o ponto de escuta separado para celulares. A câmera do celular continua podendo abrir a página de pareamento. Durante o desenvolvimento, `BILLDESK_AUTOSTART=0` restringe o aplicativo de desktop ao uso de serviços já em execução.

O desenvolvimento de novos fluxos de trabalho se concentra no Flutter. Durante a transição, mantenha o ambiente legado para garantir a compatibilidade e aplicar correções de segurança. A revisão no desktop abrange os dados do comprador e do fornecedor, os identificadores fiscais, o tipo de documento, o subtotal, o valor pago, o saldo e todas as seis categorias de despesa. A revisão em lote permite confirmar cada empresa individualmente e usar a lista compartilhada de tipos de fatura. O seletor de arquivos do desktop permite selecionar vários arquivos. Antes de desativar o ambiente web, ainda é preciso avaliar as diferenças em relação ao navegador ao arrastar e soltar arquivos e ao consultar vários originais na mesma tela.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### Compilar e empacotar no macOS

Para compilar localmente em um Mac com Apple Silicon, primeiro conclua a [configuração a partir do código-fonte](#iniciar-o-serviço-compartilhado-a-partir-do-código-fonte) para criar `.venv` e baixar os modelos. Instale o Flutter, o Xcode, o `uv` e uma versão autônoma do Python 3.11 que possa ser movida para outro diretório (`uv python install 3.11 --python-preference only-managed`). Execute os comandos na raiz do repositório e verifique se o caminho de destino `releases/macos/Billdesk.app` está livre. Antes de redistribuir o pacote local gerado, é preciso [revisar as bibliotecas nativas e os modelos](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview).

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

`--macos-pkg` também cria um pacote local para o Instalador do macOS com destino em `/Applications/Billdesk.app`. Apenas o pacote do aplicativo é preparado para instalação. O instalador não é assinado e o aplicativo usa uma assinatura ad hoc local. Omita essa opção para gerar somente o aplicativo.

Use essa compilação apenas localmente. O processo separado de distribuição para macOS usa `--public-opencv` com um ambiente de execução congelado. Consulte a [lista de verificação de lançamento](docs/release-checklist.md#macos-apple-silicon-installer) para conhecer as etapas de inventário, análise de licenças e verificação.

O interpretador incluído no pacote fica em `Contents/Resources/backend/runtime/bin/`. Verifique a assinatura e a inicialização no sistema de destino. Durante o desenvolvimento, substitua os caminhos detectados automaticamente com `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS` ou `BILLDESK_DATA`.

### Compilações autônomas para Windows e Linux

Compile no sistema operacional de destino com o Flutter e o `uv`. Na raiz do repositório, execute `uv python install 3.11` para obter um interpretador autônomo. Prepare o diretório `models/` com o [script de configuração dos modelos](setup_models.py). As opções `--build-runtime --models models` incluem o Python e os modelos de OCR offline no pacote de desktop. Verifique a compilação de cada plataforma separadamente antes da distribuição.

- **Windows x64.** Instale o Visual Studio com a carga de trabalho Desktop development with C++ e o CMake. Execute estes comandos no PowerShell.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Verifique o instalador nativo ou o pacote, além da inicialização e do encerramento do backend no Windows.

- **Linux.** Instale os cabeçalhos de desenvolvimento do GTK 3 (`libgtk-3-dev`), o Clang, o CMake, o Ninja e o `pkg-config`. No ARM64, o empacotador adiciona uma fonte de pacotes wheel do PaddlePaddle para CPU destinada ao ambiente de execução integrado.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (Em computadores Linux com ARM64, substitua `x64` por `arm64`.)

## Iniciar o serviço compartilhado a partir do código-fonte

Para executar o serviço separadamente durante o desenvolvimento ou em uma instalação no escritório, use o Python 3.11. Os comandos a seguir usam um shell POSIX. A instalação baixa as dependências e os modelos de detecção e reconhecimento do PP-OCRv5.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

Inicie o serviço na raiz do repositório. Para o desenvolvimento, escolha um diretório descartável para `BILLDESK_DATA`, defina `BILLDESK_LAN_IP=127.0.0.1` e confira se as portas estão livres.

```sh
.venv/bin/python serve.py
```

Abra o aplicativo de desktop em Flutter. Use **Connection settings** na tela de login para se conectar a outra estação de trabalho por HTTPS. Se o serviço tiver sido iniciado separadamente, copie o código de configuração de `bootstrap.token` no diretório de dados do serviço e crie a conta de administrador com um e-mail corporativo e uma senha. O aplicativo de desktop só preenche esse campo automaticamente quando ele próprio inicia o serviço local. Mantenha o código em sigilo. O serviço o remove após a configuração.

O domínio do e-mail do administrador é o domínio do espaço de trabalho. Em **Members**, insira o e-mail corporativo de um colega e selecione **Invite from my work email** para abrir um rascunho no aplicativo de e-mail padrão. O destinatário, o assunto e o link de ativação de uso único são preenchidos automaticamente. Escolha sua conta corporativa como remetente e envie o e-mail. Se você usa webmail e não tem um aplicativo de e-mail padrão, pode copiar a mensagem para o webmail. O envio do convite dispensa a configuração de SMTP no Billdesk.

O convite expira em 72 horas. Na tela de login do aplicativo de desktop, use **Connection settings** para selecionar o endereço do espaço de trabalho indicado no convite. Escolha **Activate with link**, cole o link completo, confirme o e-mail e defina uma senha. O aplicativo verifica o endereço do espaço de trabalho antes de enviar o token. Ao desativar um membro, o sistema revoga as sessões desse membro no espaço de trabalho. Os celulares vinculados a ele também perdem o acesso. Gerencie as credenciais individuais dos dispositivos em **Settings → Devices and sync**.

Em **Members**, use **Assigned entities** para controlar o acesso. A opção padrão é **All entities**. Escolha **Selected entities** para restringir o acesso a empresas específicas e, se desejar, habilite **Allow access to unassigned invoices**. Essas restrições se aplicam à fila de revisão, às exportações, aos resumos mensais, ao status do Odoo e ao registro de atividades da caixa de e-mail. Um arquivo enviado e atribuído a outra empresa permanece no espaço de trabalho à disposição dos colegas autorizados. Os administradores têm acesso total. Ao mesclar um cliente com outro, as permissões de acesso do primeiro são transferidas para o cliente de destino. Ao excluir um cliente, as permissões dele são removidas.

Um celular pareado herda as permissões do membro ao qual está vinculado. Um celular pareado pelo sistema antigo e sem vínculo com um membro mantém amplo acesso de leitura e pode enviar arquivos e salvar rascunhos, mas não pode aprová-los. Vincule o celular a um membro ou revogue o acesso em **Settings → Devices and sync**.

Depois de entrar, selecione PDFs ou imagens na caixa de entrada. Revise os campos ao lado de cada original e aprove a fatura para incluí-la na exportação para o Excel. Use recibos fictícios nos testes. O limite é de 20 MB por arquivo. No desktop, os PDFs podem ter até 25 páginas. O texto incorporado aos PDFs é lido localmente. Para documentos digitalizados e fotos, são usados os modelos locais do PaddleOCR.

### Abrir o espaço de trabalho na rede do escritório

Para compartilhar um livro contábil com outros clientes de desktop, configure um nome DNS interno para o computador que hospeda o serviço e um certificado TLS em que os demais computadores confiem. Os colegas devem inserir o endereço HTTPS do escritório em **Connection settings** no aplicativo de desktop. Substitua o nome do host e os caminhos dos certificados do exemplo abaixo.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

O serviço escuta no adaptador de rede local selecionado e na porta indicada em `BILLDESK_WEB_ORIGIN`. Se o computador tiver vários adaptadores, defina `BILLDESK_LAN_IP` com o endereço da interface da rede do escritório. Permita o acesso a essa porta a partir da rede do escritório. A API de desktop na interface de loopback e o ponto de escuta para celulares usam portas diferentes. Use a URL do escritório nos convites aos colegas.

## Rascunhos de faturas de fornecedores no Odoo 18

Um membro conectado ao espaço de trabalho pode enviar uma fatura aprovada em CNY para uma instalação do Odoo 18 Community em infraestrutura própria. Cada envio gera um único rascunho de fatura de fornecedor (`account.move`, `in_invoice`). O conector lê os dados cadastrais existentes e cria esse rascunho. Ele não contabiliza, edita nem exclui faturas e não cria empresas, fornecedores, impostos, contas ou diários. Essa API não está disponível nos celulares pareados.

Teste o [conector](odoo_vendor_bills.py) com um banco de dados descartável do Odoo antes de usá-lo com registros contábeis. Se a resposta se perder, verifique o rascunho existente e o status do envio antes de tentar novamente.

### Limites

- O destino é o Odoo 18 Community em infraestrutura própria, acessado por XML-RPC. A URL deve apontar para a raiz do site. O conector chama `/xmlrpc/2/common` e `/xmlrpc/2/object`. O Odoo Online e outras versões principais ficam fora do escopo.
- O conector aceita um único imposto percentual não incluído no preço. O arredondamento é feito para o múltiplo de 0.01 mais próximo e, em caso de empate, para o de maior valor absoluto. Para um valor líquido de 100.00 com alíquota de 6%, o imposto é de 6.00 e o total é de 106.00. Depois de criar o rascunho, o conector o lê novamente e exige que os valores coincidam.
- São rejeitados impostos incluídos no preço, agrupados, compostos, fixos, calculados por divisão ou rateados. O campo de imposto também não pode ficar em branco. Antes de enviar, informe `0.00` ou o valor conhecido do imposto. Informar `0.00` explicitamente cria uma linha sem imposto.
- A moeda da empresa deve ser CNY, estar ativa e ter arredondamento de 0.01. O fornecedor já deve estar cadastrado com aquele nome exato, ser identificado como fornecedor e não ter uma posição fiscal atribuída.
- Se houver mais de um diário de compras, defina `BILLDESK_ODOO_PURCHASE_JOURNAL`. Se houver mais de oito impostos sobre compras, defina `BILLDESK_ODOO_PURCHASE_TAX` com o nome exato de um único imposto.
- Nos reenvios, o conector confere o marcador do Billdesk e o ID do Odoo armazenado. Também verifica se já existe uma fatura do mesmo fornecedor com o mesmo número de fatura. Confira os conflitos e as alterações remotas no Odoo. A contabilização continua sendo uma etapa manual.

### Acesso

Use uma conta de usuário do Odoo já existente na empresa de destino e dedicada à integração. O usuário precisa ter permissão para consultar a empresa, a moeda CNY, o fornecedor, a conta de despesas, o diário de compras, o imposto sobre compras e as linhas de repartição do imposto da fatura. Também deve poder criar um rascunho de fatura de fornecedor. Armazene a chave de API desse usuário somente no ambiente do processo do servidor.

As rotas do Billdesk a seguir exigem uma sessão de membro.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` consulta o status. Aceita até 200 IDs.
- `POST /api/odoo/vendor-bills` com `{"doc_ids": [1, 2]}` envia rascunhos. Aceita até 10 IDs.

### Ambiente

Defina estas variáveis no processo que executa `serve.py`. O exemplo usa valores ilustrativos. Forneça a chave de API por meio da configuração protegida do processo. O uso de HTTPS é obrigatório, exceto em endereços de loopback (`http://127.0.0.1:8069`, `http://localhost` ou `http://[::1]:8069`). Não inclua na URL um usuário, uma chave, uma string de consulta ou o caminho `/xmlrpc`. O tempo limite é opcional e pode variar de 3 a 30 segundos. O padrão é de 15 segundos.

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

Você pode omitir `BILLDESK_ODOO_PURCHASE_TAX` e `BILLDESK_ODOO_PURCHASE_JOURNAL` quando houver no Odoo apenas um imposto sobre compras que atenda aos critérios e um único diário de compras.

### Enviar um rascunho

1. No Odoo, confirme a empresa, a moeda CNY, o fornecedor, a conta de despesas, o diário de compras e um único imposto percentual não incluído no preço.
2. No Billdesk, confira o fornecedor, o número da fatura, a data, a descrição, o valor bruto e o imposto antes de aprovar a fatura em CNY. Se confirmar que o imposto é zero, informe o zero explicitamente.
3. Feche o Billdesk se ele estiver executando um backend local que ele próprio iniciou.
4. Exporte as variáveis e inicie `serve.py`. Depois, abra o Billdesk. O aplicativo reutiliza `http://127.0.0.1:8876` e não encerra esse processo ao sair.
5. Faça o envio a partir de uma sessão de membro. Se a resposta se perder, confira o rascunho no Odoo com base na fatura antes de tentar novamente. Revise e contabilize o rascunho no Odoo.

### Backend empacotado

Ao iniciar um backend, o aplicativo de desktop copia para ele o ambiente do próprio processo e acrescenta `BILLDESK_DATA`, as portas e os caminhos de cache. Se o aplicativo for aberto pelo Finder ou pelo menu Iniciar, as variáveis exportadas em um terminal poderão estar ausentes. Dê preferência à execução separada de `serve.py` descrita acima para que o aplicativo reutilize um processo que já tenha as variáveis do Odoo.

Configure esse processo para usar o mesmo livro contábil. O aplicativo empacotado usa `BILLDESK_DATA` quando essa variável está definida. Caso contrário, usa `billdesk-workspace` no diretório de suporte do aplicativo. Quando o serviço é executado a partir de uma cópia local do código-fonte, ele usa `data/` ao lado de `serve.py`.

Para iniciar manualmente o backend incluído no pacote, use o interpretador da sua plataforma e defina a pasta `backend` do pacote como diretório de trabalho.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

Primeiro, exporte as mesmas variáveis `BILLDESK_ODOO_*` e defina `BILLDESK_DATA` com o diretório do espaço de trabalho existente. Não grave segredos no pacote do aplicativo.

Verifique o conector em uma cópia local do código-fonte.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## Origens das faturas

Abra **Sources** no espaço de trabalho do desktop. Em **Online platforms**, escolha **Alibaba Cloud** ou **Mail intake**. Em **Files and devices**, use **Intake folder** ou **Local files**. Os administradores também podem parear um celular. Na caixa de entrada e no livro de faturas revisadas, **All sources** permite filtrar pela origem da importação registrada em cada documento.

O [catálogo de origens do Flutter](mobile/lib/desktop/desktop_sources.dart) lista as integrações de desktop. No ambiente de trabalho web legado, o [catálogo de origens](static/sources.js) registra cada painel em `#sources/<key>`. Cada novo provedor online fornece seu próprio painel e controlador para o fluxo de login, listagem e download. O controlador recebe `setActive(true)` quando o usuário abre essa origem e `setActive(false)` quando sai dela. As opções de envio de arquivos e de pareamento acionam diretamente as ações já disponíveis no espaço de trabalho.

## Pasta fixa de entrega de faturas

Abra **Intake folder** para ver ou copiar o caminho exato da pasta no diretório de dados do serviço. O sistema que produz os arquivos pode entregar um PDF, XML, OFD ou ZIP assim que a geração estiver concluída. Para fazer a entrega em uma operação atômica, execute o comando a seguir no computador que hospeda o serviço.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

A ferramenta de publicação prepara o arquivo em uma área privada e só torna o nome definitivo visível após o término da gravação. Se o nome já existir, a ferramenta verifica se os conteúdos são idênticos. O aplicativo de desktop verifica o diretório enquanto a aba correspondente está visível. Selecione os originais desejados e clique em **Import selected** para enviá-los para revisão. Os originais permanecem na pasta de entrega. A lista da Alibaba Cloud também oferece **Export to intake folder** para os originais selecionados. Quando os itens de pedido visíveis no sistema oficial cobrem o valor total da fatura, essa ação reúne no mesmo pacote o PDF e os rateios mensais desses itens.

O limite por PDF é de 20 MB. Os arquivos ZIP podem conter até 80 MB de dados descompactados. Um arquivo CSV opcional em UTF-8 na raiz do ZIP pode fornecer os rateios por período de faturamento. Use exatamente o nome de arquivo e os cabeçalhos definidos por `MANIFEST` e `COLUMNS` em [invoice_drop.py](invoice_drop.py). Cada linha faz referência a uma fatura do mesmo ZIP. O emitente, a data de emissão e o valor bruto devem coincidir com os dados do PDF. Os períodos de faturamento ausentes permanecem desconhecidos. Os rateios verificados aparecem nos detalhes da revisão e em uma planilha separada na exportação das faturas aprovadas.

## Selecionar faturas da Alibaba Cloud

Instale o `agent-browser` e o Chrome ou o Chromium no computador que hospeda o serviço. No aplicativo de desktop em Flutter, escolha **Sources → Alibaba Cloud** para abrir a lista de faturas. O navegador mantém a sessão autenticada da Alibaba Cloud. Para fazer buscas locais por mês ou receber sugestões locais de revisão, execute o Ollama com `qwen3:4b` no computador que hospeda o serviço.

### Importar faturas emitidas

Primeiro, solicite a emissão no console da Alibaba Cloud. O Billdesk usa a sessão autenticada do console para obter os originais emitidos.

| Etapa | Ação do operador | O que o espaço de trabalho faz |
| --- | --- | --- |
| Conexão | Escolha **Connect to Alibaba Cloud**. Se solicitado, entre na conta correta e conclua a verificação na janela oficial do Chrome. | Detecta o retorno após o login e carrega a lista uma única vez. As mudanças de página e as consultas de detalhes ocorrem em abas em segundo plano. |
| Busca | Navegue pelas páginas ou informe um único mês de emissão em **Search with local Qwen**. | Lê a tabela oficial e os detalhes por meio de scripts do navegador. A busca por mês envia o texto da pesquisa e o contexto do calendário ao Qwen local. O espaço de trabalho usa o mês do calendário retornado para filtrar as datas de emissão verificadas em todas as páginas. |
| Seleção e entrega | Marque as linhas desejadas. Escolha **Import selected** para enviá-las à caixa de entrada de revisão ou **Export to intake folder** para deixar os originais prontos para importar mais tarde. | Obtém e verifica os PDFs selecionados. Para importar os arquivos já preparados, abra **Intake folder** e escolha **Import selected** quando quiser prosseguir. Na importação direta, **Invoice record only** salva o registro visível e uma captura de tela da origem. |
| Revisão | Abra **Inbox**, compare os campos com o original e escolha **Confirm review**. | O serviço verifica o texto e os valores localmente. As sugestões locais e a função opcional **AI fill**, que usa um provedor, têm [fluxos de dados diferentes](PRIVACY.md#when-data-moves). Quem revisa a fatura decide quais valores aprovar. |
| Exportação | Escolha **Export Excel** após a revisão. | Gera o livro de faturas revisadas em CNY e, quando disponíveis, os rateios verificados por mês de consumo. Uma fatura pode se referir a um mês diferente do mês de emissão. |

**Imported · View** abre o registro existente no livro contábil. O registro aparece em **Inbox** enquanto aguarda revisão e em **Reviewed ledger** após a aprovação. Se houver um erro de download ou de verificação em uma nova linha, ela permanece selecionada para uma nova tentativa.

Para uma foto ou um PDF que contenha apenas imagens, use a caixa de entrada do desktop. Páginas com texto incorporado insuficiente acionam o PaddleOCR local. A câmera do celular usa o reconhecimento de texto do próprio dispositivo. O navegador lê diretamente a tabela oficial de faturas.

## Conectar o celular

Conecte o celular que executa o Billdesk e o computador do espaço de trabalho à mesma rede confiável. No desktop, abra **Settings → Devices and sync → Manage phones** e selecione o membro ao qual deseja vincular o celular. No celular, escolha **Connect to workbench → Scan to pair**. Escaneie o código QR ou selecione a imagem dele na galeria do celular. A leitura do código e a entrada manual usam o mesmo convite de uso único, válido por cinco minutos. Mantenha o link, o código e a imagem do QR em sigilo.

A câmera do sistema também permite abrir o código QR em um navegador. Copie o convite, abra o Billdesk, toque em **Paste pairing link**, confira o endereço e confirme. Abrir a página não consome o convite. Se o navegador exibir um alerta sobre o certificado local, escaneie o código pelo Billdesk, que verifica a impressão digital do certificado. Reinicie o serviço após mudar de rede para que os novos convites mostrem o endereço atual do serviço.

O celular pareado envia os originais recém-capturados e os campos obtidos por OCR para a caixa de entrada compartilhada. No menu do aplicativo móvel, você pode selecionar para envio as faturas criadas inicialmente offline na caixa de entrada independente. O celular verifica se há alterações enquanto a caixa de entrada compartilhada está aberta. O banco de dados compartilhado verifica as versões das revisões e as correspondências entre os hashes dos arquivos. O livro contábil exporta as faturas revisadas nas moedas originais.

Os celulares pareados usam TLS, fixação de certificado e um token de dispositivo revogável. Para revogar o acesso de um celular, abra **Settings → Devices and sync**. Os originais já baixados permanecem no celular. O banco de dados e a identidade do espaço de trabalho ficam no diretório de dados do serviço. Para selecionar outro adaptador de rede, defina `BILLDESK_LAN_IP` com o endereço IPv4 desse adaptador na rede local antes de iniciar o serviço.

## Como contribuir

Consulte o [guia de contribuição](CONTRIBUTING.md) para obter orientações sobre branches, testes e pull requests. Use exemplos fictícios e execute as [verificações de desenvolvimento](#verificações-de-desenvolvimento) pertinentes. Para enviar relatos em caráter privado, siga as instruções de [SECURITY.md](SECURITY.md). Os mantenedores podem consultar o [guia de publicação do código-fonte](docs/source-publication.md) e a [lista de verificação de lançamento](docs/release-checklist.md).

## Verificações de desenvolvimento

Depois de instalar as dependências do Python, execute a suíte de testes de desktop na raiz do repositório. Os testes de navegação pelas faturas usam o agent-browser e o Chrome ou o Chromium. O teste de convite abre uma janela isolada de composição de e-mail no Firefox por meio do Playwright. Para incluir esse teste, instale o navegador com `.venv/bin/python -m playwright install firefox`.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

Execute as verificações do Flutter para dispositivos móveis e desktop a partir de `mobile/`.

```sh
flutter pub get
flutter analyze
flutter test
```

Volte à raiz do repositório e execute os testes isolados de ponta a ponta do aplicativo de desktop para macOS com livros contábeis temporários, portas efêmeras e os exemplos incluídos no pacote.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

A simulação opcional de atualização requer um pacote separado da versão `0.4.1` do aplicativo. Substitua o caminho do exemplo abaixo pelo caminho desse pacote.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
