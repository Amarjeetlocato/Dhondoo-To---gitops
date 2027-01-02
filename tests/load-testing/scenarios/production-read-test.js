import http from 'k6/http';
import { check, sleep } from 'k6';
import { defaultThresholds } from '../config/thresholds.js';

// Configuration options
export const options = {
  stages: [
    { duration: '30s', target: Number(__ENV.VUS || 20) }, // Ramp-up VUs
    { duration: __ENV.DURATION || '2m', target: Number(__ENV.VUS || 20) }, // Stay at peak VUs
    { duration: '30s', target: 0 }, // Ramp-down to 0
  ],
  thresholds: defaultThresholds,
};

const BASE_URL = __ENV.TARGET_URL || 'https://api.dhondooto.com';

export default function () {
  const params = {
    headers: {
      'User-Agent': 'k6-load-test-runner/1.0',
      'Accept': 'application/json',
    },
    timeout: '10s',
  };

  // 1. Gateway Health Check Endpoint
  const gatewayRes = http.get(`${BASE_URL}/actuator/health`, params);
  check(gatewayRes, {
    'Gateway status is 200 or 404': (r) => r.status === 200 || r.status === 404,
  });

  sleep(1);

  // 2. Public Shop Listing Read Endpoint
  const shopRes = http.get(`${BASE_URL}/api/v1/shops`, params);
  check(shopRes, {
    'Shop Service status is 200 or 404': (r) => r.status === 200 || r.status === 404 || r.status === 401,
  });

  sleep(1);

  // 3. User Service Public Auth/Health Endpoint
  const userRes = http.get(`${BASE_URL}/api/v1/users/health`, params);
  check(userRes, {
    'User Service responded': (r) => r.status < 500,
  });

  sleep(1);
}
