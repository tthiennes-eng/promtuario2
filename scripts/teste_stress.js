// ============================================================================
// SIGOdonto — Script de Teste de Stress e Concorrência (Grafana k6)
// ============================================================================
// ATENÇÃO: Execute SEMPRE em ambiente de TESTES/HOMOLOGAÇÃO (nunca em produção).
//
// Como executar (na pasta raiz do projeto):
//   k6 run \
//     -e BASE_URL="http://localhost:5000" \
//     -e TEST_EMAIL="seu_email_admin@teste.com" \
//     -e TEST_PASSWORD="sua_senha_de_teste" \
//     scripts/teste_stress.js
//
// Opções extras (opcionais):
//   -e MODE="quick"          -> teste rápido (~40 segundos, até 50 usuários)
//   -e MODE="full"           -> teste completo (~3 minutos, até 200 usuários) [padrão]
//   -e RACE_VUS="30"         -> quantas pessoas disputam o mesmo horário ao mesmo tempo
//   -e PATIENT_ID="<guid>"   -> fixa um paciente específico (se omitido, busca automaticamente)
//   -e CLINIC_ID="<guid>"    -> fixa uma clínica específica (se omitido, busca automaticamente)
// ============================================================================

import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter } from 'k6/metrics';

const BASE_URL = (__ENV.BASE_URL || 'http://localhost:5000').replace(/\/+$/, '');
const TEST_EMAIL = __ENV.TEST_EMAIL || '';
const TEST_PASSWORD = __ENV.TEST_PASSWORD || '';
const MODE = (__ENV.MODE || 'full').toLowerCase();
const RACE_VUS = Math.max(2, parseInt(__ENV.RACE_VUS || '30', 10) || 30);

const server5xxErrors = new Counter('server_5xx_errors');
const bookingCreated = new Counter('booking_201_created');
const bookingConflict = new Counter('booking_409_conflict');
const bookingUnexpected = new Counter('booking_unexpected_status');

const rampStages =
  MODE === 'quick'
    ? [
        { duration: '10s', target: 20 },
        { duration: '20s', target: 50 },
        { duration: '10s', target: 0 },
      ]
    : [
        { duration: '30s', target: 50 },
        { duration: '1m', target: 120 },
        { duration: '1m', target: 200 },
        { duration: '30s', target: 0 },
      ];

export const options = {
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  scenarios: {
    // 1) Carga crescente simulando vários usuários abrindo agenda, pacientes e clínicas
    navegacao_simultanea: {
      executor: 'ramping-vus',
      startVUs: 5,
      stages: rampStages,
      exec: 'browseClinic',
    },
    // 2) Disputa concorrente: N usuários tentando agendar o MESMO paciente no MESMO horário
    disputa_horario: {
      executor: 'per-vu-iterations',
      vus: RACE_VUS,
      iterations: 1,
      startTime: MODE === 'quick' ? '5s' : '15s',
      exec: 'concurrentBookingRace',
    },
  },
  thresholds: {
    http_req_duration: ['p(95)<500', 'p(99)<1500'],
    server_5xx_errors: ['count==0'],
    booking_unexpected_status: ['count==0'],
  },
};

function pickFutureSlotIso() {
  // Gera uma janela futura única (entre 45 e 300 dias à frente, às 14:00 UTC)
  // para que cada execução do teste use um horário limpo.
  const daysAhead = 45 + (Math.floor(Date.now() / 1000) % 250);
  const start = new Date();
  start.setUTCDate(start.getUTCDate() + daysAhead);
  start.setUTCHours(14, 0, 0, 0);
  const end = new Date(start.getTime() + 60 * 60 * 1000);
  return {
    startIso: start.toISOString(),
    endIso: end.toISOString(),
  };
}

export function setup() {
  if (!TEST_EMAIL || !TEST_PASSWORD) {
    throw new Error(
      'Informe TEST_EMAIL e TEST_PASSWORD. Exemplo: k6 run -e BASE_URL="http://localhost:5000" -e TEST_EMAIL="admin@..." -e TEST_PASSWORD="..." scripts/teste_stress.js'
    );
  }

  // 1) Verifica se o servidor está de pé
  const healthRes = http.get(`${BASE_URL}/health/ready`);
  if (healthRes.status !== 200 && healthRes.status !== 503) {
    throw new Error(
      `Servidor inacessível em ${BASE_URL}/health/ready (HTTP ${healthRes.status}). Verifique se a API está ligada.`
    );
  }

  // 2) Autentica o usuário de teste
  const loginRes = http.post(
    `${BASE_URL}/api/auth/login`,
    JSON.stringify({ email: TEST_EMAIL, password: TEST_PASSWORD }),
    { headers: { 'Content-Type': 'application/json' } }
  );

  if (loginRes.status !== 200) {
    throw new Error(
      `Falha no login de teste (HTTP ${loginRes.status}). Confira TEST_EMAIL e TEST_PASSWORD.`
    );
  }

  const loginBody = loginRes.json();
  const token = loginBody && (loginBody.accessToken || loginBody.token);
  if (!token) {
    throw new Error('Login retornou HTTP 200, mas sem accessToken.');
  }

  const authHeaders = { Authorization: `Bearer ${token}` };

  // 3) Descobre automaticamente 1 clínica ativa e 1 paciente ativo (se não informados)
  let clinicId = __ENV.CLINIC_ID || '';
  if (!clinicId) {
    const clinicsRes = http.get(`${BASE_URL}/api/clinics?onlyActive=true`, {
      headers: authHeaders,
    });
    if (clinicsRes.status === 200) {
      const body = clinicsRes.json();
      const list = Array.isArray(body) ? body : (body && body.items) || [];
      if (list.length > 0 && list[0].id) {
        clinicId = list[0].id;
      }
    }
  }

  let patientId = __ENV.PATIENT_ID || '';
  if (!patientId) {
    const patientsRes = http.get(`${BASE_URL}/api/patients?page=1&pageSize=10`, {
      headers: authHeaders,
    });
    if (patientsRes.status === 200) {
      const body = patientsRes.json();
      const list = Array.isArray(body) ? body : (body && body.items) || [];
      if (list.length > 0 && list[0].id) {
        patientId = list[0].id;
      }
    }
  }

  const slot = pickFutureSlotIso();
  const now = new Date();
  const rangeStart = new Date(now.getTime() - 15 * 24 * 60 * 60 * 1000).toISOString();
  const rangeEnd = new Date(now.getTime() + 45 * 24 * 60 * 60 * 1000).toISOString();

  return {
    token,
    clinicId,
    patientId,
    slotStart: slot.startIso,
    slotEnd: slot.endIso,
    rangeStart,
    rangeEnd,
  };
}

export function browseClinic(data) {
  const headers = { Authorization: `Bearer ${data.token}` };

  // Consulta agenda paginada (valida paginação determinística e índices compostos)
  const rAppt = http.get(
    `${BASE_URL}/api/appointments?start=${encodeURIComponent(data.rangeStart)}&end=${encodeURIComponent(data.rangeEnd)}&page=1&pageSize=100`,
    { headers, tags: { endpoint: 'appointments_paged' } }
  );
  if (rAppt.status >= 500) server5xxErrors.add(1);
  check(rAppt, { 'agenda retornou 200': (r) => r.status === 200 });

  // Consulta lista de pacientes paginada
  const rPatients = http.get(`${BASE_URL}/api/patients?page=1&pageSize=50`, {
    headers,
    tags: { endpoint: 'patients_paged' },
  });
  if (rPatients.status >= 500) server5xxErrors.add(1);
  check(rPatients, { 'pacientes retornou 200': (r) => r.status === 200 });

  // Consulta clínicas ativas
  const rClinics = http.get(`${BASE_URL}/api/clinics?onlyActive=true`, {
    headers,
    tags: { endpoint: 'clinics' },
  });
  if (rClinics.status >= 500) server5xxErrors.add(1);
  check(rClinics, { 'clinicas retornou 200': (r) => r.status === 200 });

  sleep(0.5);
}

export function concurrentBookingRace(data) {
  if (!data.patientId || !data.clinicId) {
    // Sem paciente ou clínica cadastrados no ambiente de testes: ignora corrida sem falhar o resto
    return;
  }

  const headers = {
    Authorization: `Bearer ${data.token}`,
    'Content-Type': 'application/json',
  };

  const payload = JSON.stringify({
    patientId: data.patientId,
    clinicId: data.clinicId,
    startTime: data.slotStart,
    endTime: data.slotEnd,
    procedureName: 'Teste de Stress Concorrencia',
  });

  const res = http.post(`${BASE_URL}/api/appointments`, payload, {
    headers,
    tags: { endpoint: 'appointments_create_race' },
  });

  if (res.status === 201) {
    bookingCreated.add(1);
  } else if (res.status === 409) {
    bookingConflict.add(1);
  } else if (res.status >= 500) {
    server5xxErrors.add(1);
    bookingUnexpected.add(1);
  } else {
    bookingUnexpected.add(1);
  }

  check(res, {
    'disputa de horario retornou 201 ou 409': (r) => r.status === 201 || r.status === 409,
  });
}

export function handleSummary(data) {
  const dur = (data.metrics.http_req_duration && data.metrics.http_req_duration.values) || {};
  const p95 = typeof dur['p(95)'] === 'number' ? dur['p(95)'].toFixed(1) : 'N/A';
  const p99 = typeof dur['p(99)'] === 'number' ? dur['p(99)'].toFixed(1) : 'N/A';
  const totalReqs =
    data.metrics.http_reqs && data.metrics.http_reqs.values
      ? data.metrics.http_reqs.values.count
      : 0;
  const err5xx =
    data.metrics.server_5xx_errors && data.metrics.server_5xx_errors.values
      ? data.metrics.server_5xx_errors.values.count
      : 0;
  const created =
    data.metrics.booking_201_created && data.metrics.booking_201_created.values
      ? data.metrics.booking_201_created.values.count
      : 0;
  const conflicts =
    data.metrics.booking_409_conflict && data.metrics.booking_409_conflict.values
      ? data.metrics.booking_409_conflict.values.count
      : 0;

  const tempoOk = typeof dur['p(95)'] === 'number' && dur['p(95)'] < 500;
  const errosOk = err5xx === 0;
  const corridaExecutada = created + conflicts > 0;
  const corridaOk = !corridaExecutada || created <= 1;

  const lines = [
    '',
    '====================================================================',
    '  RESUMO DO TESTE DE STRESS — SIGOdonto',
    '====================================================================',
    `  Servidor testado : ${BASE_URL} (modo: ${MODE})`,
    `  Total de acessos : ${totalReqs} requisicoes`,
    `  Tempo p95 / p99  : ${p95} ms / ${p99} ms  ${tempoOk ? '[OK - Rapido]' : '[ATENCAO - Acima de 500ms]'}`,
    `  Erros 5xx (API)  : ${err5xx}  ${errosOk ? '[OK - Zero falhas internas]' : '[FALHA - Ocorreram erros internos]'}`,
    corridaExecutada
      ? `  Disputa horario  : ${created} criado(s), ${conflicts} bloqueado(s)  ${corridaOk ? '[OK - Sem agendamento duplo]' : '[FALHA - Agendamento duplo detectado]'}`
      : '  Disputa horario  : Nao executada (cadastre ao menos 1 clinica e 1 paciente no ambiente de testes)',
    '====================================================================',
    `  VEREDITO FINAL   : ${tempoOk && errosOk && corridaOk ? 'APROVADO' : 'REQUER ANALISE'}`,
    '====================================================================',
    '',
  ];

  return {
    stdout: lines.join('\n'),
  };
}
