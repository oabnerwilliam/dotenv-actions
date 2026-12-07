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
| `token` | sim | — | Token de ingestão do projeto |
| `environment` | sim | — | Ambiente, como o seu pipeline o chama |
| `service` | sim | — | Serviço, como cadastrado no .env (nome ou id do repositório) |
| `branch` | não | branch ou tag do workflow | Branch publicada |
| `commit` | não | commit do workflow | Commit publicado. Vazio é aceito |
| `fail-on-error` | não | `'true'` | Só `'false'` (em qualquer caixa) tolera falha. Qualquer outro valor falha |

\* Informe `url` ou defina `ENV_API_URL`; sem as duas, o passo falha.

## O que ela faz e não faz

- **Falha de verdade** (passo vermelho) quando falta uma entrada obrigatória, quando não há base (`url` e `ENV_API_URL` vazias), quando a base não é `https://`, tem `?` ou `#`, ou ainda termina em `/ingest/deploys` (o formato da v1; a action acrescenta o caminho). São erros de configuração, e `fail-on-error: 'false'` não os esconde.
- **Obedece a `fail-on-error`** quando o aviso em si falha: API fora do ar, token recusado ou nomes não aceitos.
- **Cuida do token**: ele é mascarado no log e enviado ao `curl` por stdin, não pela linha de comando. A base é validada pelo **host de verdade**: espaço, `\`, `@` (que esconderia outro host, como em `https://env.acme.example@outro.example`) e caractere de controle são recusados. Em `http://`, só `localhost` e `127.0.0.1`, com porta opcional. Um token com aspas, `\` ou caractere de controle também é recusado.
- O host aceita só letras, números, `.` e `-` (mais a porta). Nomes com acento (IDN) e endereços IPv6 entre colchetes não são aceitos; para um IDN, use a forma `xn--...`.
- Um prefixo de caminho legítimo (`https://env.acme.example/api`) vale. Só quem tem uma base que termina exatamente em `/ingest/deploys` recebe o aviso do formato antigo.
- **Não executa o que vier nas entradas**: branch ou serviço com aspas, `$(...)` ou crase viram texto no JSON, nunca comando.
- Exige runner **Linux ou macOS** (usa `bash`, `curl` e `jq`, que já vêm no `ubuntu-latest`). Windows não é suportado.
- Só **avisa**: não lê nada do seu repositório nem faz outra chamada além da do aviso.

## Segurança: fixe por SHA se a sua empresa exige

`@v2` acompanha as correções, mas é uma tag móvel. Para fixar uma versão exata, use o SHA do commit de uma release:

```yaml
uses: oabnerwilliam/dotenv-actions/notify-deploy@<sha-do-commit> # v2.0.0
```

O código inteiro está em [`notify.sh`](notify.sh), com cerca de 150 linhas (a maioria é validação), para quem quiser ler antes de usar.

## Desenvolvimento

```bash
shellcheck notify-deploy/notify.sh test/notify-deploy.test.sh
bash test/notify-deploy.test.sh   # precisa de bash, curl, jq e node
```

Os testes sobem um servidor falso local (`test/fake-server.mjs`); nada sai da máquina.
