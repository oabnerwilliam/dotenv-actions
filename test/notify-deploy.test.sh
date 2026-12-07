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

requisicoes() { wc -l <"$SAIDA" | tr -d ' '; }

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

echo "base_do_servidor_vem_da_entrada_ou_da_variavel"
# Entrada e variável vazias: erro que explica as duas saídas, sem rede.
subir_servidor 200
URL="" rodar
assert_eq "nenhuma das duas: sai com 1" "1" "$CODIGO"
assert_contains "nenhuma das duas: cita a variável" "$SAIDA_ERRO" "ENV_API_URL"
assert_contains "nenhuma das duas: cita a entrada" "$SAIDA_ERRO" "url"
assert_eq "nenhuma das duas: nada enviado" "0" "$(requisicoes)"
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
# Só espaços (ou quebra de linha) vale como vazio, tanto na entrada quanto na variável.
subir_servidor 200
URL="   " rodar "ENV_API_URL=  "
assert_eq "só espaços: sai com 1" "1" "$CODIGO"
assert_eq "só espaços: nada enviado" "0" "$(requisicoes)"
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

echo
if [[ "$falhas" -gt 0 ]]; then
  echo "$falhas de $total verificações falharam."
  exit 1
fi
echo "Todas as $total verificações passaram."
