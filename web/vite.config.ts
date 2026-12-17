/// <reference types="vitest/config" />
import tailwindcss from '@tailwindcss/vite';
import react from '@vitejs/plugin-react';
import { fileURLToPath } from 'node:url';
import { defineConfig } from 'vite';

const src = (dir: string) => fileURLToPath(new URL(`./src/${dir}`, import.meta.url));
const api = `http://127.0.0.1:${process.env.AQ_WEB_PORT ?? '8796'}`;

export default defineConfig({
	plugins: [react(), tailwindcss()],
	resolve: { alias: { '@modules': src('modules'), '@features': src('features') } },
	server: { proxy: { '/api': api } },
	test: { include: ['src/**/*.unit.test.ts'] },
});
