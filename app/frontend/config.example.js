// Copy to config.js for local development. In CI this file is generated
// from `terraform output` (see .github/workflows/deploy.yml).
// None of these values is a secret (client ID, tenant ID and URLs are public).
window.APP_CONFIG = {
  clientId: "<spa_client_id output>",
  tenantId: "<tenant_id output>",
  apiUrl: "<api_url output>",
  gaMeasurementId: "G-XXXXXXXXXX",
};
