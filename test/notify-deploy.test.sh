#!/usr/bin/env bash
# Testes do notify-deploy/notify.sh contra um servidor HTTP falso (test/fake-server.mjs).
# Uso: bash test/notify-deploy.test.sh
# Precisa de: bash, curl, jq e node. Sai com 1 se algum teste falhar.
set -uo pipefail

AQUI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPT="$AQUI/../notify-deploy/notify.sh"
SERVIDOR="$AQUI/fake-server.mjs"
TMPD="$(mktemp -d)"
TOKEN="envp_TESTE_FALSO_nao_e_um_token_de_verdade"
# Modo sem segredo (OIDC): o servidor falso entrega este JWT (três partes, sem assinatura de verdade)
# a quem pedir com o token de pedido certo.
PROJETO="3f2b8c1e-5d4a-4e7b-9c6d-1a2b3c4d5e6f"
PEDIDO="oidc-pedido-falso-do-teste"
JWT_FALSO="eyJhbGciOiJSUzI1NiJ9.eyJyZXBvc2l0b3J5IjoiYWNtZS9hdGxhcy1hcGkifQ.QVNTSU5BVFVSQS1GQUxTQQ"
export OIDC_REQUEST_TOKEN="$PEDIDO" OIDC_JWT="$JWT_FALSO"
SERVER_PID=""

falhas=0
total=0

parar_servidor() {
  if [[ -n "$SERVER_PID" ]]; then
    kill "$SERVER_PID" 2>/dev/null
    wait "$SERVER_PID" 2>/dev/null
    SERVER_PID=""
  fi
}
trap 'parar_servidor; rm -rf "$TMPD"' EXIT

# O jq do Windows troca quebra de linha simples por CRLF na saída; a opção -b evita isso.
# Em Linux, usa o jq puro.
jqt() {
  if jq -b -n . >/dev/null 2>&1; then jq -b "$@"; else jq "$@"; fi
}

ok() { total=$((total + 1)); echo "  ok   $1"; }
ruim() { total=$((total + 1)); falhas=$((falhas + 1)); echo "  FALHOU  $1"; echo "         $2"; }

assert_eq() { # nome esperado obtido
  if [[ "$2" == "$3" ]]; then ok "$1"; else ruim "$1" "esperado: [$2] obtido: [$3]"; fi
}
assert_contains() { # nome texto trecho
  if [[ "$2" == *"$3"* ]]; then ok "$1"; else ruim "$1" "[$2] não contém [$3]"; fi
}
assert_not_contains() { # nome texto trecho
  if [[ "$2" != *"$3"* ]]; then ok "$1"; else ruim "$1" "[$2] contém [$3]"; fi
}

# Sobe o servidor falso numa porta sorteada. Define PORTA e SAIDA. Se a porta estiver ocupada
# ou reservada (o Windows reserva faixas), sorteia outra, até 10 vezes.
subir_servidor() { # status
  parar_servidor
  for _tentativa in $(seq 1 10); do
    PORTA=$((20000 + RANDOM % 20000))
    SAIDA="$TMPD/saida-$RANDOM.jsonl"
    : > "$SAIDA"
    node "$SERVIDOR" "$PORTA" "$1" "$SAIDA" 2>/dev/null &
    SERVER_PID=$!
    for _ in $(seq 1 30); do
      [[ -f "$SAIDA.pronto" ]] && return 0
      kill -0 "$SERVER_PID" 2>/dev/null || break
      sleep 0.1
    done
    parar_servidor
  done
  echo "Servidor falso não subiu" >&2
  exit 2
}

# Roda o notify.sh com um ambiente limpo e as entradas padrão válidas. Variáveis ENV_* já
# definidas pelo teste (por `env` na chamada) valem mais que as padrão.
# Define CODIGO, SAIDA_PADRAO e SAIDA_ERRO.
rodar() {
  local url="${URL-http://127.0.0.1:$PORTA}"
  env -i PATH="$PATH" TMPDIR="$TMPD" \
    ENV_URL="$url" ENV_TOKEN="$TOKEN" ENV_ENVIRONMENT="producao" ENV_SERVICE="atlas-api" \
    ENV_BRANCH="main" ENV_COMMIT="0123456789abcdef0123456789abcdef01234567" ENV_FAIL_ON_ERROR="true" \
    "$@" bash "$SCRIPT" >"$TMPD/stdout" 2>"$TMPD/stderr"
  CODIGO=$?
  SAIDA_PADRAO="$(cat "$TMPD/stdout")"
  SAIDA_ERRO="$(cat "$TMPD/stderr")"
}

# O endereço oficial do .env, embutido no notify.sh como último recurso. Se mudar, mude aqui também.
ENDERECO_EMBUTIDO="https://api.dotenv.tech"

# Um `curl` falso, só para os testes do endereço embutido (que é de verdade e não pode ser chamado):
# registra o endereço (o último argumento), todos os argumentos e o stdin (a configuração `-K -`,
# por onde a credencial deve chegar). Ao pedido do JWT (endereço com `audience=`) responde 200 com
# um JWT de teste no arquivo de `--output`; a qualquer outro, 202. Entra no PATH só nas chamadas
# de `rodar_sem_rede`.
mkdir -p "$TMPD/bin"
cat >"$TMPD/bin/curl" <<'FALSO'
#!/usr/bin/env bash
cat >>"$CURL_FALSO_STDIN"
saida=""
anterior=""
for ultimo; do
  [[ "$anterior" == "--output" ]] && saida="$ultimo"
  anterior="$ultimo"
done
printf '%s\n' "$ultimo" >>"$CURL_FALSO_ENDERECOS"
printf '%s\n' "$*" >>"$CURL_FALSO_ARGUMENTOS"
if [[ "$ultimo" == *audience=* ]]; then
  printf '{"value":"%s"}' "$CURL_FALSO_JWT" >"$saida"
  printf '200'
else
  printf '202'
fi
FALSO
chmod +x "$TMPD/bin/curl"

# Como `rodar`, mas com o `curl` falso: nenhuma requisição sai da máquina.
rodar_sem_rede() {
  : >"$TMPD/curl-falso.txt"
  : >"$TMPD/curl-falso-args.txt"
  : >"$TMPD/curl-falso-stdin.txt"
  rodar PATH="$TMPD/bin:$PATH" CURL_FALSO_ENDERECOS="$TMPD/curl-falso.txt" \
    CURL_FALSO_ARGUMENTOS="$TMPD/curl-falso-args.txt" CURL_FALSO_STDIN="$TMPD/curl-falso-stdin.txt" \
    CURL_FALSO_JWT="$JWT_FALSO" "$@"
}

# O endereço que o `curl` falso recebeu na última chamada.
chamado() { tail -n1 "$TMPD/curl-falso.txt"; }

requisicoes() { wc -l <"$SAIDA" | tr -d ' '; }

# Quantas requisições de um método (GET = pedido do JWT, POST = aviso) o servidor recebeu.
contar() { grep -c "\"method\":\"$1\"" "$SAIDA" || true; }

# Como `rodar`, mas no modo sem segredo: sem token, com o projeto e as variáveis do runner.
rodar_oidc() {
  rodar ENV_TOKEN= ENV_PROJECT="$PROJETO" \
    ACTIONS_ID_TOKEN_REQUEST_URL="http://127.0.0.1:$PORTA/_oidc?api-version=2.0" \
    ACTIONS_ID_TOKEN_REQUEST_TOKEN="$PEDIDO" "$@"
}

echo "corpo_tem_os_campos"
subir_servidor 200
rodar
assert_eq "sai com 0" "0" "$CODIGO"
assert_eq "uma requisição" "1" "$(requisicoes)"
linha="$(head -n1 "$SAIDA")"
assert_eq "método" "POST" "$(jqt -r .method <<<"$linha")"
assert_eq "caminho" "/ingest/deploys" "$(jqt -r .path <<<"$linha")"
assert_eq "autorização" "Bearer $TOKEN" "$(jqt -r .authorization <<<"$linha")"
corpo="$(jqt -r .body <<<"$linha")"
assert_eq "environment" "producao" "$(jqt -r .environment <<<"$corpo")"
assert_eq "service" "atlas-api" "$(jqt -r .service <<<"$corpo")"
assert_eq "branch" "main" "$(jqt -r .branch <<<"$corpo")"
assert_eq "commit" "0123456789abcdef0123456789abcdef01234567" "$(jqt -r .commit <<<"$corpo")"

echo "commit_vazio_sai_sem_o_campo"
subir_servidor 200
rodar ENV_COMMIT=""
assert_eq "sai com 0" "0" "$CODIGO"
corpo="$(jqt -r .body <<<"$(head -n1 "$SAIDA")")"
assert_eq "sem a chave commit" "false" "$(jqt 'has("commit")' <<<"$corpo")"

echo "branch_estranha_vira_json_valido"
subir_servidor 200
# shellcheck disable=SC2016  # as aspas simples são de propósito: `$(...)` deve ficar literal
estranha='feat/a"b$(touch '"$TMPD"'/pwned)`touch '"$TMPD"'/pwned2`x\ç'
rodar "ENV_BRANCH=$estranha"
assert_eq "sai com 0" "0" "$CODIGO"
corpo="$(jqt -r .body <<<"$(head -n1 "$SAIDA")")"
assert_eq "texto idêntico" "$estranha" "$(jqt -r .branch <<<"$corpo")"
assert_eq "nada foi executado" "nao" "$([[ -e "$TMPD/pwned" || -e "$TMPD/pwned2" ]] && echo sim || echo nao)"
subir_servidor 200
com_quebra=$'a\nb'
rodar "ENV_BRANCH=$com_quebra"
corpo="$(jqt -r .body <<<"$(head -n1 "$SAIDA")")"
assert_eq "quebra de linha preservada" "$com_quebra" "$(jqt -r .branch <<<"$corpo")"

echo "faltando_entrada_obrigatoria"
for nome in ENV_TOKEN ENV_ENVIRONMENT ENV_SERVICE; do
  subir_servidor 200
  rodar "$nome="
  assert_eq "$nome vazio: sai com 1" "1" "$CODIGO"
  assert_contains "$nome vazio: nomeia a entrada" "$SAIDA_ERRO" "$nome"
  assert_contains "$nome vazio: erro em pt-BR" "$SAIDA_ERRO" "::error::"
  assert_eq "$nome vazio: nada enviado" "0" "$(requisicoes)"
  assert_not_contains "$nome vazio: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"
done

echo "url_http_remota_recusada"
subir_servidor 200
URL="http://api.acme.example" rodar
assert_eq "http remoto: sai com 1" "1" "$CODIGO"
assert_contains "http remoto: pede https" "$SAIDA_ERRO" "https://"
assert_eq "http remoto: nada enviado" "0" "$(requisicoes)"
assert_not_contains "http remoto: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"
URL="http://localhost:$PORTA" rodar
assert_eq "localhost é aceito" "0" "$CODIGO"
unset URL

echo "base_do_servidor_vem_da_entrada_da_variavel_ou_do_endereco_embutido"
# Entrada e variável vazias: vale o endereço embutido na action. O `curl` falso só registra o
# endereço chamado, então nada sai da máquina e o endereço real é conferido.
URL="" rodar_sem_rede
assert_eq "nenhuma das duas: sai com 0" "0" "$CODIGO"
assert_eq "nenhuma das duas: chama o endereço embutido" "$ENDERECO_EMBUTIDO/ingest/deploys" "$(chamado)"
assert_contains "nenhuma das duas: avisa no log qual endereço usa" "$SAIDA_PADRAO" "::notice::"
assert_contains "nenhuma das duas: o aviso cita o endereço" "$SAIDA_PADRAO" "$ENDERECO_EMBUTIDO"
assert_not_contains "nenhuma das duas: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"
# Com a entrada ou a variável, não há o que avisar.
URL="https://entrada.acme.example" rodar_sem_rede
assert_not_contains "com url: sem aviso do endereço embutido" "$SAIDA_PADRAO" "::notice::"
URL="" rodar_sem_rede "ENV_API_URL=https://variavel.acme.example"
assert_not_contains "com ENV_API_URL: sem aviso do endereço embutido" "$SAIDA_PADRAO" "::notice::"
URL="" rodar_sem_rede
# Só espaços (ou quebra de linha) vale como vazio, tanto na entrada quanto na variável.
URL="   " rodar_sem_rede "ENV_API_URL=  "
assert_eq "só espaços: sai com 0" "0" "$CODIGO"
assert_eq "só espaços: chama o endereço embutido" "$ENDERECO_EMBUTIDO/ingest/deploys" "$(chamado)"
# A variável do job vence o endereço embutido; a entrada vence os dois.
URL="" rodar_sem_rede "ENV_API_URL=https://variavel.acme.example"
assert_eq "variável vence o embutido" "https://variavel.acme.example/ingest/deploys" "$(chamado)"
URL="https://entrada.acme.example" rodar_sem_rede "ENV_API_URL=https://variavel.acme.example"
assert_eq "entrada vence a variável e o embutido" "https://entrada.acme.example/ingest/deploys" "$(chamado)"
# A credencial chega ao curl pela configuração do stdin (`-K -`), nunca pelos argumentos.
URL="" rodar_sem_rede
assert_contains "embutido: o token chega pelo stdin" "$(cat "$TMPD/curl-falso-stdin.txt")" "Authorization: Bearer $TOKEN"
assert_not_contains "embutido: o token não vai à linha de comando" "$(cat "$TMPD/curl-falso-args.txt")" "$TOKEN"
# O modo sem segredo com o endereço embutido: o JWT é pedido com a audiência igual a ele (é o que a
# API compara) e o aviso vai ao endereço embutido, sem cabeçalho de projeto.
URL="" rodar_sem_rede ENV_TOKEN= ENV_PROJECT= ACTIONS_ID_TOKEN_REQUEST_URL="http://127.0.0.1:1/_oidc?api-version=2.0" \
  ACTIONS_ID_TOKEN_REQUEST_TOKEN="$PEDIDO"
assert_eq "oidc com o embutido: sai com 0" "0" "$CODIGO"
assert_contains "oidc com o embutido: audiência igual ao endereço embutido" "$(head -n1 "$TMPD/curl-falso.txt")" "audience=https%3A%2F%2Fapi.dotenv.tech"
assert_eq "oidc com o embutido: o aviso vai ao endereço embutido" "$ENDERECO_EMBUTIDO/ingest/deploys" "$(chamado)"
assert_contains "oidc com o embutido: o aviso vai com o JWT" "$(cat "$TMPD/curl-falso-stdin.txt")" "Authorization: Bearer $JWT_FALSO"
assert_not_contains "oidc com o embutido: sem project, sem cabeçalho de projeto" "$(cat "$TMPD/curl-falso-args.txt")" "X-Project-Id"
# Só a variável do job: funciona.
subir_servidor 200
URL="" rodar "ENV_API_URL=http://127.0.0.1:$PORTA"
assert_eq "só a variável: sai com 0" "0" "$CODIGO"
assert_eq "só a variável: caminho" "/ingest/deploys" "$(jqt -r .path <<<"$(head -n1 "$SAIDA")")"
# A entrada vence a variável (a variável aponta para uma porta sem ninguém).
subir_servidor 200
rodar "ENV_API_URL=http://127.0.0.1:1"
assert_eq "entrada vence a variável: sai com 0" "0" "$CODIGO"
assert_eq "entrada vence a variável: uma requisição" "1" "$(requisicoes)"
subir_servidor 200
URL="  " rodar "ENV_API_URL=http://127.0.0.1:$PORTA"
assert_eq "entrada só com espaços cai na variável: sai com 0" "0" "$CODIGO"
URL=" http://127.0.0.1:$PORTA " rodar
assert_eq "espaços em volta da base são aparados" "0" "$CODIGO"
unset URL

echo "o_caminho_e_interno"
# Barra no fim, uma ou várias, não muda nada.
for sufixo in "/" "///"; do
  subir_servidor 200
  URL="http://127.0.0.1:$PORTA$sufixo" rodar
  assert_eq "base com '$sufixo' no fim: sai com 0" "0" "$CODIGO"
  assert_eq "base com '$sufixo' no fim: caminho" "/ingest/deploys" "$(jqt -r .path <<<"$(head -n1 "$SAIDA")")"
done
# Prefixo de caminho da instalação (a API atrás de /api).
subir_servidor 200
URL="http://127.0.0.1:$PORTA/api" rodar
assert_eq "prefixo /api: sai com 0" "0" "$CODIGO"
assert_eq "prefixo /api: caminho" "/api/ingest/deploys" "$(jqt -r .path <<<"$(head -n1 "$SAIDA")")"
# O formato antigo (endereço completo) é recusado com uma explicação, sem rede.
for antigo in "/ingest/deploys" "/ingest/deploys/"; do
  subir_servidor 200
  URL="http://127.0.0.1:$PORTA$antigo" rodar
  assert_eq "formato antigo '$antigo': sai com 1" "1" "$CODIGO"
  assert_contains "formato antigo '$antigo': pede só a base" "$SAIDA_ERRO" "só a base"
  assert_eq "formato antigo '$antigo': nada enviado" "0" "$(requisicoes)"
done
# Pergunta e fragmento não fazem sentido numa base.
for lixo in "?a=1" "#x"; do
  subir_servidor 200
  URL="http://127.0.0.1:$PORTA$lixo" rodar
  assert_eq "base com '$lixo': sai com 1" "1" "$CODIGO"
  assert_contains "base com '$lixo': ::error::" "$SAIDA_ERRO" "::error::"
  assert_eq "base com '$lixo': nada enviado" "0" "$(requisicoes)"
done
unset URL

echo "o_token_so_vai_ao_host_pretendido"
# O host de verdade é o que vem depois do `@` (ou da barra invertida): validar só o prefixo deixaria
# o token ir para outro lugar. Todos estes casos devem ser recusados ANTES de qualquer rede, com a
# mensagem de endereço inválido (e não por falha de conexão).
subir_servidor 200
# shellcheck disable=SC1003  # uma barra invertida literal, de propósito
barra='\'
for ruim in \
  "https://env.acme.example@evil.invalid" \
  "https://env.acme.example:443@evil.invalid" \
  "https://evil.invalid${barra}@x" \
  "https://evil.invalid${barra}.env.acme.example" \
  "http://localhost:80@evil.invalid" \
  "http://127.0.0.1:1@evil.invalid" \
  "https://env.acme .example" \
  $'https://env.acme.example\nevil.invalid' \
  $'https://env.acme.example\tx' \
  "https://" \
  "https://:443" \
  "https://-env.acme.example" \
  "/"; do
  URL="$ruim" rodar
  assert_eq "base '$ruim': sai com 1" "1" "$CODIGO"
  assert_contains "base '$ruim': endereço inválido" "$SAIDA_ERRO" "::error::"
  assert_not_contains "base '$ruim': não tentou a rede" "$SAIDA_ERRO" "Não foi possível falar"
  assert_not_contains "base '$ruim': sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"
done
# Os dois primeiros (userinfo) precisam da mensagem específica, para não passarem por falha de rede.
URL="https://env.acme.example@evil.invalid" rodar
assert_contains "userinfo: mensagem de endereço inválido" "$SAIDA_ERRO" "não é um endereço válido"
URL="http://localhost:80@evil.invalid" rodar
assert_contains "userinfo em localhost: mensagem de endereço inválido" "$SAIDA_ERRO" "não é um endereço válido"
# O host de http precisa ser exatamente localhost ou 127.0.0.1, não um nome que comece assim.
for ruim in "http://localhost.evil.invalid" "http://127.0.0.1.evil.invalid" "http://localhost:80.evil.invalid"; do
  URL="$ruim" rodar
  assert_eq "http '$ruim': sai com 1" "1" "$CODIGO"
  assert_contains "http '$ruim': pede https" "$SAIDA_ERRO" "https://"
done
assert_eq "nada chegou ao servidor" "0" "$(requisicoes)"
unset URL

echo "chaves_e_colchetes_na_base_nao_viram_varias_requisicoes"
# Sem `--globoff`, o curl expandiria {a,b} e [1-3] em várias requisições e concatenaria os status.
subir_servidor 200
URL="http://127.0.0.1:$PORTA/{a,b}" rodar
assert_eq "chaves no caminho: sai com 0" "0" "$CODIGO"
assert_eq "chaves no caminho: uma só requisição" "1" "$(requisicoes)"
subir_servidor 200
URL="http://127.0.0.1:$PORTA/x[1-3]" rodar
assert_eq "colchetes no caminho: sai com 0" "0" "$CODIGO"
assert_eq "colchetes no caminho: uma só requisição" "1" "$(requisicoes)"
unset URL

echo "token_com_caractere_perigoso"
# O token entra numa configuração do curl lida do stdin: aspas, barra invertida e quebra de linha
# poderiam injetar opções. É recusado antes de qualquer rede, sem aparecer no log.
subir_servidor 200
for perigoso in 'envp_a"b' 'envp_a\b' $'envp_a\nb' $'envp_a\tb'; do
  rodar "ENV_TOKEN=$perigoso"
  assert_eq "token com caractere perigoso: sai com 1" "1" "$CODIGO"
  assert_contains "token com caractere perigoso: ::error::" "$SAIDA_ERRO" "::error::"
  assert_not_contains "token com caractere perigoso: sem o valor no log" "$SAIDA_ERRO$SAIDA_PADRAO" "envp_a"
done
assert_eq "token perigoso: nada enviado" "0" "$(requisicoes)"

echo "resposta_401_ligado_falha"
subir_servidor 401
rodar ENV_FAIL_ON_ERROR=true
assert_eq "401 ligado: sai com 1" "1" "$CODIGO"
assert_contains "401 ligado: ::error::" "$SAIDA_ERRO" "::error::"
assert_contains "401 ligado: cita o status" "$SAIDA_ERRO" "401"
assert_not_contains "401 ligado: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"

echo "resposta_500_desligado_avisa"
subir_servidor 500
rodar ENV_FAIL_ON_ERROR=false
assert_eq "500 desligado: sai com 0" "0" "$CODIGO"
assert_contains "500 desligado: ::warning::" "$SAIDA_ERRO" "::warning::"
assert_not_contains "500 desligado: sem ::error::" "$SAIDA_ERRO" "::error::"
assert_not_contains "500 desligado: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"

echo "sem_servidor_desligado_avisa"
parar_servidor
inicio=$SECONDS
rodar ENV_FAIL_ON_ERROR=false
assert_eq "sem servidor desligado: sai com 0" "0" "$CODIGO"
assert_contains "sem servidor desligado: ::warning::" "$SAIDA_ERRO" "::warning::"
assert_eq "termina em menos de 20 s" "sim" "$([[ $((SECONDS - inicio)) -lt 20 ]] && echo sim || echo nao)"
assert_not_contains "sem servidor: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"
rodar ENV_FAIL_ON_ERROR=true
assert_eq "sem servidor ligado: sai com 1" "1" "$CODIGO"
assert_not_contains "sem servidor ligado: sem token no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$TOKEN"

echo "valores_estranhos_de_fail_on_error"
for valor in false False FALSE; do
  subir_servidor 500
  rodar "ENV_FAIL_ON_ERROR=$valor"
  assert_eq "'$valor' desliga: sai com 0" "0" "$CODIGO"
done
for valor in no 0 "" talvez; do
  subir_servidor 500
  rodar "ENV_FAIL_ON_ERROR=$valor"
  assert_eq "'$valor' mantém ligado: sai com 1" "1" "$CODIGO"
done
subir_servidor 500
CODIGO_SEM=$(env -i PATH="$PATH" TMPDIR="$TMPD" ENV_URL="http://127.0.0.1:$PORTA" ENV_TOKEN="$TOKEN"   ENV_ENVIRONMENT=producao ENV_SERVICE=atlas-api bash "$SCRIPT" >/dev/null 2>&1; echo $?)
assert_eq "variável ausente mantém ligado: sai com 1" "1" "$CODIGO_SEM"

echo "entrada_obrigatoria_falha_mesmo_com_fail_on_error_false"
subir_servidor 200
rodar ENV_FAIL_ON_ERROR=false ENV_TOKEN=
assert_eq "configuração errada continua falhando" "1" "$CODIGO"

echo "oidc_sem_permissao_do_job"
# Sem `permissions: id-token: write` o runner não expõe as duas variáveis: é erro de configuração,
# mesmo com fail-on-error desligado, e a mensagem diz o que fazer.
subir_servidor 202
for faltando in ACTIONS_ID_TOKEN_REQUEST_URL ACTIONS_ID_TOKEN_REQUEST_TOKEN; do
  rodar_oidc "$faltando=" ENV_FAIL_ON_ERROR=false
  assert_eq "sem $faltando: sai com 1" "1" "$CODIGO"
  assert_contains "sem $faltando: explica a permissão" "$SAIDA_ERRO" "id-token: write"
  assert_contains "sem $faltando: ::error::" "$SAIDA_ERRO" "::error::"
done
assert_eq "sem permissão: nada pedido nem enviado" "0" "$(requisicoes)"

echo "oidc_project_e_opcional_mas_se_vier_tem_de_ser_um_uuid"
subir_servidor 202
# shellcheck disable=SC2016  # `$(...)` e crase ficam literais, de propósito
for ruim in "abc" "3f2b8c1e-5d4a-4e7b-9c6d-1a2b3c4d5e6" "3f2b8c1e-5d4a-4e7b-9c6d-1a2b3c4d5e6fa" \
  "3f2b8c1e5d4a4e7b9c6d1a2b3c4d5e6f" '"; touch '"$TMPD"'/pwned' '$(touch '"$TMPD"'/pwned)' 'x`touch '"$TMPD"'/pwned`'; do
  rodar_oidc "ENV_PROJECT=$ruim" ENV_FAIL_ON_ERROR=false
  assert_eq "project '$ruim': sai com 1" "1" "$CODIGO"
  assert_contains "project '$ruim': ::error::" "$SAIDA_ERRO" "::error::"
done
assert_eq "project ruim: nada pedido nem enviado" "0" "$(requisicoes)"
assert_eq "project ruim: nada foi executado" "nao" "$([[ -e "$TMPD/pwned" ]] && echo sim || echo nao)"
# Maiúsculas valem.
subir_servidor 202
rodar_oidc "ENV_PROJECT=3F2B8C1E-5D4A-4E7B-9C6D-1A2B3C4D5E6F"
assert_eq "project em maiúsculas: sai com 0" "0" "$CODIGO"
# Sem o project (o caso comum depois do primeiro aviso): o aviso vai, sem o cabeçalho.
subir_servidor 202
rodar_oidc ENV_PROJECT=
assert_eq "sem project: sai com 0" "0" "$CODIGO"
assert_eq "sem project: um pedido do JWT" "1" "$(contar GET)"
assert_eq "sem project: um aviso" "1" "$(contar POST)"
aviso="$(grep '"method":"POST"' "$SAIDA" | head -n1)"
assert_eq "sem project: sem cabeçalho de projeto" "null" "$(jqt -r .projectId <<<"$aviso")"
assert_eq "sem project: o aviso vai com o JWT" "Bearer $JWT_FALSO" "$(jqt -r .authorization <<<"$aviso")"
# Um 401 sem project explica o caminho (o repositório pode ainda não estar confirmado); com project,
# a mensagem não sugere o que a pessoa já fez.
subir_servidor 401
rodar_oidc ENV_PROJECT=
assert_eq "sem project, 401: sai com 1" "1" "$CODIGO"
assert_contains "sem project, 401: sugere informar o project" "$SAIDA_ERRO" "informe project"
assert_contains "sem project, 401: é uma das causas, não a única" "$SAIDA_ERRO" "Uma das causas"
subir_servidor 401
rodar_oidc
assert_eq "com project, 401: sai com 1" "1" "$CODIGO"
assert_not_contains "com project, 401: não sugere o project" "$SAIDA_ERRO" "informe project"
# No modo token o project nunca entra: a dica não faz sentido.
subir_servidor 401
rodar
assert_eq "token, 401: sai com 1" "1" "$CODIGO"
assert_not_contains "token, 401: não sugere o project" "$SAIDA_ERRO" "informe project"

echo "oidc_caminho_feliz"
subir_servidor 202
rodar_oidc
assert_eq "oidc: sai com 0" "0" "$CODIGO"
assert_eq "oidc: um pedido do JWT" "1" "$(contar GET)"
assert_eq "oidc: um aviso" "1" "$(contar POST)"
pedido="$(grep '"method":"GET"' "$SAIDA" | head -n1)"
assert_eq "oidc: pede com o token de pedido" "bearer $PEDIDO" "$(jqt -r .authorization <<<"$pedido")"
assert_eq "oidc: audiência igual à base" "http://127.0.0.1:$PORTA" "$(jqt -r .audience <<<"$pedido")"
assert_contains "oidc: audiência codificada na URL" "$(jqt -r .path <<<"$pedido")" "audience=http%3A%2F%2F127.0.0.1%3A$PORTA"
assert_contains "oidc: mantém a pergunta que o runner já trouxe" "$(jqt -r .path <<<"$pedido")" "api-version=2.0&audience="
aviso="$(grep '"method":"POST"' "$SAIDA" | head -n1)"
assert_eq "oidc: o aviso vai com o JWT" "Bearer $JWT_FALSO" "$(jqt -r .authorization <<<"$aviso")"
assert_eq "oidc: o aviso cita o projeto" "$PROJETO" "$(jqt -r .projectId <<<"$aviso")"
assert_eq "oidc: caminho do aviso" "/ingest/deploys" "$(jqt -r .path <<<"$aviso")"
corpo="$(jqt -r .body <<<"$aviso")"
assert_eq "oidc: environment" "producao" "$(jqt -r .environment <<<"$corpo")"
assert_eq "oidc: service" "atlas-api" "$(jqt -r .service <<<"$corpo")"
assert_eq "oidc: o corpo não leva o projeto" "false" "$(jqt 'has("project")' <<<"$corpo")"

echo "oidc_endereco_do_runner_sem_pergunta"
subir_servidor 202
rodar_oidc ACTIONS_ID_TOKEN_REQUEST_URL="http://127.0.0.1:$PORTA/_oidc"
assert_eq "endereço sem pergunta: sai com 0" "0" "$CODIGO"
assert_contains "endereço sem pergunta: acrescenta com ?" \
  "$(jqt -r .path <<<"$(grep '"method":"GET"' "$SAIDA" | head -n1)")" "/_oidc?audience="

echo "oidc_audiencia_e_a_base_sem_barra_no_fim"
subir_servidor 202
URL="http://127.0.0.1:$PORTA/api//" rodar_oidc
assert_eq "base com prefixo e barras: sai com 0" "0" "$CODIGO"
assert_eq "base com prefixo e barras: audiência" "http://127.0.0.1:$PORTA/api" \
  "$(jqt -r .audience <<<"$(grep '"method":"GET"' "$SAIDA" | head -n1)")"
unset URL

echo "oidc_nao_vaza_o_jwt_nem_o_token_de_pedido"
subir_servidor 202
rodar_oidc
assert_contains "oidc: mascara o JWT" "$SAIDA_PADRAO" "::add-mask::$JWT_FALSO"
sem_mascara="$(grep -v '::add-mask::' <<<"$SAIDA_PADRAO"; echo "$SAIDA_ERRO")"
assert_not_contains "oidc: o JWT só aparece na linha do add-mask" "$sem_mascara" "$JWT_FALSO"
assert_not_contains "oidc: o token de pedido nunca aparece" "$SAIDA_PADRAO$SAIDA_ERRO" "$PEDIDO"
# Nos erros também.
subir_servidor 401
rodar_oidc
assert_eq "oidc 401: sai com 1" "1" "$CODIGO"
sem_mascara="$(grep -v '::add-mask::' <<<"$SAIDA_PADRAO"; echo "$SAIDA_ERRO")"
assert_not_contains "oidc 401: sem JWT no log fora do add-mask" "$sem_mascara" "$JWT_FALSO"
assert_not_contains "oidc 401: sem token de pedido no log" "$SAIDA_PADRAO$SAIDA_ERRO" "$PEDIDO"

echo "oidc_endereco_do_jwt_so_por_https_ou_local"
subir_servidor 202
for ruim in "http://api.evil.invalid/idtoken?x=1" "https://api.acme.example@evil.invalid/idtoken" "ftp://x/y" "/idtoken"; do
  rodar_oidc "ACTIONS_ID_TOKEN_REQUEST_URL=$ruim"
  assert_eq "endereço do JWT '$ruim': sai com 1" "1" "$CODIGO"
  assert_contains "endereço do JWT '$ruim': ::error::" "$SAIDA_ERRO" "::error::"
  assert_not_contains "endereço do JWT '$ruim': sem token de pedido no log" "$SAIDA_ERRO$SAIDA_PADRAO" "$PEDIDO"
done
assert_eq "endereço do JWT ruim: nada enviado" "0" "$(requisicoes)"
rodar_oidc "ACTIONS_ID_TOKEN_REQUEST_TOKEN=a\"b"
assert_eq "token de pedido com aspas: sai com 1" "1" "$CODIGO"
assert_eq "token de pedido com aspas: nada enviado" "0" "$(requisicoes)"

echo "oidc_falha_ao_pedir_o_jwt"
OIDC_STATUS=500 subir_servidor 202
rodar_oidc ENV_FAIL_ON_ERROR=false
assert_eq "jwt 500 desligado: sai com 0" "0" "$CODIGO"
assert_contains "jwt 500 desligado: ::warning::" "$SAIDA_ERRO" "::warning::"
assert_not_contains "jwt 500 desligado: sem ::error::" "$SAIDA_ERRO" "::error::"
assert_eq "jwt 500 desligado: aviso não enviado" "0" "$(contar POST)"
rodar_oidc ENV_FAIL_ON_ERROR=true
assert_eq "jwt 500 ligado: sai com 1" "1" "$CODIGO"
assert_contains "jwt 500 ligado: ::error::" "$SAIDA_ERRO" "::error::"
assert_eq "jwt 500 ligado: aviso não enviado" "0" "$(contar POST)"
subir_servidor 202
rodar_oidc ACTIONS_ID_TOKEN_REQUEST_TOKEN=token-errado ENV_FAIL_ON_ERROR=true
assert_eq "pedido recusado (401): sai com 1" "1" "$CODIGO"
assert_eq "pedido recusado (401): aviso não enviado" "0" "$(contar POST)"

echo "oidc_resposta_que_nao_e_um_jwt"
for lixo in "nao-e-um-jwt" "a.b" "a.b.c.d" "a..c" 'a.b.c"d' "a.b.c d"; do
  OIDC_JWT="$lixo" subir_servidor 202
  rodar_oidc
  assert_eq "value '$lixo': sai com 1" "1" "$CODIGO"
  assert_contains "value '$lixo': ::error::" "$SAIDA_ERRO" "::error::"
  assert_eq "value '$lixo': aviso não enviado" "0" "$(contar POST)"
done

echo "modo_token_ignora_o_projeto_e_o_oidc"
subir_servidor 202
rodar ENV_PROJECT="$PROJETO" ACTIONS_ID_TOKEN_REQUEST_URL="http://127.0.0.1:$PORTA/_oidc" ACTIONS_ID_TOKEN_REQUEST_TOKEN="$PEDIDO"
assert_eq "token + projeto: sai com 0" "0" "$CODIGO"
assert_eq "token + projeto: nenhum pedido de JWT" "0" "$(contar GET)"
aviso="$(head -n1 "$SAIDA")"
assert_eq "token + projeto: autorização é o token" "Bearer $TOKEN" "$(jqt -r .authorization <<<"$aviso")"
assert_eq "token + projeto: sem cabeçalho de projeto" "null" "$(jqt -r .projectId <<<"$aviso")"
subir_servidor 202
rodar ENV_PROJECT="isto não é um uuid"
assert_eq "token + projeto inválido: o projeto é ignorado" "0" "$CODIGO"

echo "aviso_repete_o_409"
# O .env responde 409 quando o aviso chega antes de a pessoa terminar de cadastrar o ambiente ou o
# serviço (corrida). Até 3 tentativas, só para 409.
subir_servidor 409,409,202
rodar
assert_eq "409,409,202: sai com 0" "0" "$CODIGO"
assert_eq "409,409,202: três chamadas" "3" "$(contar POST)"
subir_servidor 409
rodar ENV_FAIL_ON_ERROR=true
assert_eq "409 sempre ligado: sai com 1" "1" "$CODIGO"
assert_eq "409 sempre ligado: três chamadas" "3" "$(contar POST)"
assert_contains "409 sempre ligado: cita o status" "$SAIDA_ERRO" "409"
subir_servidor 409
rodar ENV_FAIL_ON_ERROR=false
assert_eq "409 sempre desligado: sai com 0" "0" "$CODIGO"
assert_eq "409 sempre desligado: três chamadas" "3" "$(contar POST)"
assert_contains "409 sempre desligado: ::warning::" "$SAIDA_ERRO" "::warning::"
subir_servidor 401
rodar
assert_eq "401 não repete: sai com 1" "1" "$CODIGO"
assert_eq "401 não repete: uma chamada" "1" "$(contar POST)"
subir_servidor 409,202
rodar_oidc
assert_eq "409 no modo sem segredo: sai com 0" "0" "$CODIGO"
assert_eq "409 no modo sem segredo: o JWT é pedido uma vez" "1" "$(contar GET)"
assert_eq "409 no modo sem segredo: duas chamadas do aviso" "2" "$(contar POST)"

echo
if [[ "$falhas" -gt 0 ]]; then
  echo "$falhas de $total verificações falharam."
  exit 1
fi
echo "Todas as $total verificações passaram."
