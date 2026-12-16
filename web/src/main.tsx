import { QueryClientProvider } from '@tanstack/react-query';
import { StrictMode } from 'react';
import { createRoot } from 'react-dom/client';
import { RouterProvider } from 'react-router-dom';

import './app/global.css';
import { createQueryClient } from './app/queryClient';
import { router } from './app/router';

const root = document.getElementById('root');
if (!root) throw new Error('missing #root');
createRoot(root).render(
	<StrictMode>
		<QueryClientProvider client={createQueryClient()}>
			<div className="flex min-h-0 min-w-0 flex-1 flex-col wrap-anywhere md:flex-row">
				<RouterProvider router={router} />
			</div>
		</QueryClientProvider>
	</StrictMode>,
);
