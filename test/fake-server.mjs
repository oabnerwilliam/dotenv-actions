// Servidor HTTP falso para testar a action sem rede de verdade.
//
// Uso: node test/fake-server.mjs <porta> <status> <arquivo-de-saida>
//
// `<status>` pode ser uma sequência separada por vírgula ("409,409,202"): a n-ésima chamada do
// aviso (POST /ingest/deploys) recebe o n-ésimo status, e o último vale para as seguintes.
//
// Cada requisição recebida vira uma linha JSON no arquivo de saída:
//   {"method", "path", "authorization", "projectId", "audience", "body"}
// Quando o servidor já está ouvindo, cria o arquivo "<arquivo-de-saida>.pronto", para o teste
// saber que pode começar.
//
// Rota GET /_oidc?audience=...: imita o endereço de identidade do runner (OIDC). Exige
// `Authorization: bearer <OIDC_REQUEST_TOKEN>` e devolve {"value":"<OIDC_JWT>"}. Configurada por
// variáveis de ambiente do servidor:
//   OIDC_REQUEST_TOKEN   o token de pedido esperado (padrão: oidc-pedido-falso)
//   OIDC_JWT             o que vai em "value" (padrão: um JWT de três partes, sem assinatura real)
//   OIDC_STATUS          o status da resposta (padrão: 200)
import { appendFileSync, writeFileSync } from 'node:fs';
import { createServer } from 'node:http';

const [portText, statusText, outFile] = process.argv.slice(2);
const port = Number(portText);
const statuses = (statusText ?? '').split(',').map(Number);

if (!Number.isInteger(port) || statuses.length === 0 || !statuses.every(Number.isInteger) || !outFile) {
  console.error('Uso: node fake-server.mjs <porta> <status[,status...]> <arquivo-de-saida>');
  process.exit(2);
}

const oidcRequestToken = process.env.OIDC_REQUEST_TOKEN ?? 'oidc-pedido-falso';
const oidcJwt = process.env.OIDC_JWT ?? 'eyJhbGciOiJub25lIn0.eyJyZXBvc2l0b3J5IjoiYWNtZS9hdGxhcy1hcGkifQ.c2VtLWFzc2luYXR1cmE';
const oidcStatus = Number(process.env.OIDC_STATUS ?? '200');

let avisos = 0;

const server = createServer((request, response) => {
  const chunks = [];
  request.on('data', (chunk) => chunks.push(chunk));
  request.on('end', () => {
    const url = new URL(request.url ?? '/', 'http://localhost');
    const line = {
      method: request.method,
      path: request.url,
      authorization: request.headers.authorization ?? null,
      projectId: request.headers['x-project-id'] ?? null,
      audience: url.searchParams.get('audience'),
      body: Buffer.concat(chunks).toString('utf8'),
    };
    appendFileSync(outFile, JSON.stringify(line) + '\n');

    if (request.method === 'GET' && url.pathname === '/_oidc') {
      if (request.headers.authorization?.toLowerCase() !== `bearer ${oidcRequestToken}`) {
        response.writeHead(401, { 'Content-Type': 'application/json' });
        response.end('{"error":"pedido sem o token certo"}');
        return;
      }
      response.writeHead(oidcStatus, { 'Content-Type': 'application/json' });
      response.end(oidcStatus < 300 ? JSON.stringify({ value: oidcJwt }) : '{"error":"falso"}');
      return;
    }

    const status = statuses[Math.min(avisos, statuses.length - 1)];
    avisos += 1;
    response.writeHead(status, { 'Content-Type': 'application/json' });
    response.end(status < 300 ? '{"id":"x","environmentMatched":true,"serviceMatched":true}' : '{"error":"falso"}');
  });
});

server.listen(port, '127.0.0.1', () => {
  writeFileSync(`${outFile}.pronto`, 'ok');
});
