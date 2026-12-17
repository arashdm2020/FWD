import { defineConfig } from 'vite'
import react from '@vitejs/plugin-react'
import tailwindcss from '@tailwindcss/vite'

const proxy = {
  '/v1': 'http://127.0.0.1:8081',
  '/healthz': 'http://127.0.0.1:8081',
  '/readyz': 'http://127.0.0.1:8081',
}

export default defineConfig({
  plugins: [react(), tailwindcss()],
  server: { host: '127.0.0.1', port: 8080, strictPort: true, proxy },
  preview: { host: '127.0.0.1', port: 8080, strictPort: true, proxy },
})
