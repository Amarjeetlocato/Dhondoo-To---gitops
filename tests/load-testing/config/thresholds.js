// tests/load-testing/config/thresholds.js
// Standard SLAs & Fail-safe Thresholds for Production & Development Load Testing

export const defaultThresholds = {
  // 95% of requests must complete below 500ms
  http_req_duration: ['p(95)<500', 'p(99)<1000'],

  // Less than 1% failed HTTP requests allowed (fail-safe protection)
  http_req_failed: ['rate<0.01'],

  // Minimum 95% successful iteration rate
  checks: ['rate>0.95'],
};

export const stressThresholds = {
  http_req_duration: ['p(95)<1000', 'p(99)<2000'],
  http_req_failed: ['rate<0.05'],
  checks: ['rate>0.90'],
};
