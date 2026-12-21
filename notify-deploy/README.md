# notify-deploy

Avisa o [.env](https://github.com/oabnerwilliam/dotenv), ao fim de um deploy, qual branch de qual serviço foi para qual ambiente. É a chamada `POST /ingest/deploys` do painel **Aviso do pipeline**, empacotada como action.

## Uso

Coloque no fim do job de deploy:

```yaml
- name: Avisar o .env
  uses: oabnerwilliam/dotenv-actions/notify-deploy@v2
  with:
    url: https://env.acme.example
    token: ${{ secrets.ENV_INGEST_TOKEN }}
    environment: producao
    service: atlas-api
```

A `url` é só a **base** do .env: a action acrescenta sozinha o caminho do aviso (`/ingest/deploys`). A base e o token aparecem no painel **Aviso do pipeline**, nas Configurações do projeto. O token é mostrado uma vez só: guarde-o num segredo do repositório (`ENV_INGEST_TOKEN` no exemplo).

### Sem segredo (OIDC)

Em vez de um token guardado num segredo, a action pode provar de qual repositório vem pela **identidade do job** (OIDC): o GitHub assina, para cada job, um JWT que diz o repositório, e o .env confere a assinatura. Não há token para guardar, trocar nem vazar.

```yaml
permissions:
  id-token: write # deixa o job pedir a identidade
  contents: read  # o que o actions/checkout precisa

jobs:
  deploy:
    runs-on: ubuntu-latest
    steps:
      # ...
      - uses: oabnerwilliam/dotenv-actions/notify-deploy@v2
        with:
          url: https://env.acme.example
          project: 3f2b8c1e-5d4a-4e7b-9c6d-1a2b3c4d5e6f # mostrado no painel Aviso do pipeline
          environment: producao
          service: atlas-api
```

Antes, um administrador cadastra o repositório (`dono/nome`) no painel **Aviso do pipeline** do projeto, na seção **Repositórios autorizados**. O painel mostra o identificador do projeto e o trecho já preenchido.

- Exige a **v2.1.0 ou mais nova** (a `@v2` acompanha; quem fixou por SHA da v2.0.0 precisa trocar).
- A `url` precisa ser exatamente o endereço público que o painel mostra: ela é a audiência do JWT, e a API a compara com o seu endereço público. Uma diferença (inclusive de prefixo de caminho) dá 401.
- Basta **omitir** `token`. A entrada `project` passa a ser obrigatória; com `token`, ela é ignorada.
- `permissions` do **job** (ou do workflow) **substitui** os padrões: ao pedir `id-token: write`, declare também `contents: read` se o job usa o `actions/checkout`. Sem `id-token: write` a action falha com uma explicação, mesmo com `fail-on-error: 'false'`.
- A audiência do JWT é a `url` do .env, então um JWT pedido para um .env não vale em outro.
- **Pull requests de forks não recebem a identidade** (o GitHub não a oferece lá): a action falha com a explicação. Faça o aviso só em deploys, não em PRs de fork.
- **A confiança é no repositório inteiro**: qualquer workflow dele, de qualquer branch, avisa o projeto. O .env não restringe por branch, `environment` ou workflow.

### Definir a base uma vez (sem `url:` em cada workflow)

Se a entrada `url` ficar vazia, a action usa a variável de ambiente `ENV_API_URL`. A action **não** lê as variáveis do GitHub (`vars`) sozinha, então o workflow as repassa uma vez:

```yaml
env:
  ENV_API_URL: ${{ vars.ENV_API_URL }} # variável do repositório ou da organização

jobs:
  deploy:
    steps:
      # ...
      - uses: oabnerwilliam/dotenv-actions/notify-deploy@v2
        with:
          token: ${{ secrets.ENV_INGEST_TOKEN }}
          environment: producao
          service: atlas-api
```

Cadastre `ENV_API_URL` em **Settings > Secrets and variables > Actions > Variables** (numa organização, vale para todos os repositórios). Para testar com um túnel local, defina `ENV_API_URL` como a base `https://...` que o túnel fornecer. Se `url` e `ENV_API_URL` vierem juntas, a entrada vence.

### Não derrubar o deploy se o .env estiver fora do ar

```yaml
- uses: oabnerwilliam/dotenv-actions/notify-deploy@v2
  if: success()
  with:
    url: https://env.acme.example
    token: ${{ secrets.ENV_INGEST_TOKEN }}
    environment: producao
    service: atlas-api
    fail-on-error: 'false'
```

Com `fail-on-error: 'false'`, se o aviso não chegar o passo termina verde e deixa um `warning` no log.

## Entradas

| Entrada | Obrigatória | Padrão | O que é |
|---|---|---|---|
| `url` | não* | `ENV_API_URL` | Base do .env, sem o caminho do aviso. Precisa ser `https://` |
| `token` | não** | — | Token de ingestão do projeto. Vazio = identidade do job (OIDC) |
| `project` | não** | — | Identificador do projeto (UUID do painel). Obrigatório sem `token`; ignorado com `token` |
| `environment` | sim | — | Ambiente, como o seu pipeline o chama |
| `service` | sim | — | Serviço, como cadastrado no .env (nome ou id do repositório) |
| `branch` | não | branch ou tag do workflow | Branch publicada |
| `commit` | não | commit do workflow | Commit publicado. Vazio é aceito |
| `fail-on-error` | não | `'true'` | Só `'false'` (em qualquer caixa) tolera falha. Qualquer outro valor falha |

\* Informe `url` ou defina `ENV_API_URL`; sem as duas, o passo falha.

\** Informe `token` **ou** use o modo sem segredo (sem `token`, com `project` e `permissions: id-token: write`).

## O que ela faz e não faz

- **Falha de verdade** (passo vermelho) quando falta uma entrada obrigatória, quando não há base (`url` e `ENV_API_URL` vazias), quando a base não é `https://`, tem `?` ou `#`, ou ainda termina em `/ingest/deploys` (o formato da v1; a action acrescenta o caminho). No modo sem segredo, também quando o job não tem `id-token: write` ou o `project` não é um UUID. São erros de configuração, e `fail-on-error: 'false'` não os esconde.
- **Obedece a `fail-on-error`** quando o aviso em si falha: API fora do ar, token recusado, identidade do job não obtida ou nomes não aceitos.
- **Repete o aviso se a API responde 409** (o aviso chegou no meio de uma gravação): até 3 tentativas, com 2 s de espera. Timeout, 429 e 5xx são repetidos pelo `curl`. Os demais erros (401, 404...) não se repetem.
- **Cuida do token** (e do JWT, no modo sem segredo): ele é mascarado no log e enviado ao `curl` por stdin, não pela linha de comando. A base é validada pelo **host de verdade**: espaço, `\`, `@` (que esconderia outro host, como em `https://env.acme.example@outro.example`) e caractere de controle são recusados. Em `http://`, só `localhost` e `127.0.0.1`, com porta opcional. Um token com aspas, `\` ou caractere de controle também é recusado. O token de pedido da identidade do job e o JWT passam pelo `curl` por stdin, e o endereço do runner segue a mesma regra de `https://` (ou `localhost`).
- O host aceita só letras, números, `.` e `-` (mais a porta). Nomes com acento (IDN) e endereços IPv6 entre colchetes não são aceitos; para um IDN, use a forma `xn--...`.
- Um prefixo de caminho legítimo (`https://env.acme.example/api`) vale. Só quem tem uma base que termina exatamente em `/ingest/deploys` recebe o aviso do formato antigo.
- **Não executa o que vier nas entradas**: branch ou serviço com aspas, `$(...)` ou crase viram texto no JSON, nunca comando.
- Exige runner **Linux ou macOS** (usa `bash`, `curl` e `jq`, que já vêm no `ubuntu-latest`). Windows não é suportado.
- Só **avisa**: não lê nada do seu repositório nem faz outra chamada além da do aviso (e, no modo sem segredo, a do pedido da identidade ao runner).

## Segurança: fixe por SHA se a sua empresa exige

`@v2` acompanha as correções, mas é uma tag móvel. Para fixar uma versão exata, use o SHA do commit de uma release:

```yaml
uses: oabnerwilliam/dotenv-actions/notify-deploy@<sha-do-commit> # v2.1.0
```

O código inteiro está em [`notify.sh`](notify.sh), com cerca de 250 linhas (a maioria é validação), para quem quiser ler antes de usar.

## Desenvolvimento

```bash
shellcheck notify-deploy/notify.sh test/notify-deploy.test.sh
bash test/notify-deploy.test.sh   # precisa de bash, curl, jq e node
```

Os testes sobem um servidor falso local (`test/fake-server.mjs`); nada sai da máquina.
