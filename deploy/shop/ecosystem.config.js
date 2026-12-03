// pm2 process for the SuperApp backend on the shop.ai.co.zw server.
// Start:   pm2 start ~/superapp/deploy/ecosystem.config.js && pm2 save
// Restart: pm2 restart superapp-api
// Settings come from ~/superapp/backend/.env (dotenv), not from this file.
module.exports = {
  apps: [
    {
      name: 'superapp-api',
      cwd: '/home/tanaka/superapp/backend',
      script: 'index.js',
      instances: 1, // the KYC and payment jobs must not run twice
      exec_mode: 'fork',
      max_memory_restart: '400M',
      env: { NODE_ENV: 'production' },
    },
  ],
};
