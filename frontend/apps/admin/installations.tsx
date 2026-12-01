import type { ReactNode } from 'react'
import { api } from '@epicpanel/core'
import { InstallationsProvider } from '@epicpanel/ui'
import type {
  InstallChoice, InstallJob, InstallServerRef,
  InstallationRuntime, InstallationsAdapter,
} from '@epicpanel/ui'
import { adminview } from './adminview'

export const ADMIN_INSTALL_CATALOG = [
  { type: 'php', label: 'PHP', versions: ['8.1', '8.2', '8.3', '8.4', '8.5'], defaultVersion: '8.3' },
  { type: 'node', label: 'Node.js', versions: ['20', '22', '24'], defaultVersion: '22' },
  { type: 'python', label: 'Python', versions: ['3.12', '3.13'], defaultVersion: '3.13' },
  { type: 'go', label: 'Go', versions: ['1.26', '1.27'], defaultVersion: '1.26' },
  { type: 'java', label: 'Java', versions: ['21', '25'], defaultVersion: '21' },
  { type: 'apache', label: 'Apache', versions: ['2.4'], defaultVersion: '2.4' },
  { type: 'openlitespeed', label: 'OpenLiteSpeed', versions: ['1.8'], defaultVersion: '1.8' },
  { type: 'redis', label: 'Redis', versions: ['latest'], defaultVersion: 'latest' },
  { type: 'dbtools', label: 'DB Tools', versions: ['latest'], defaultVersion: 'latest' },
]

const INSTALL_JOB_TYPES = new Set([
  'install_runtime', 'remove_runtime', 'install_database_tools',
  'install_extension', 'remove_extension',
])

async function loadFleet(): Promise<{ servers: InstallServerRef[]; runtimes: InstallationRuntime[] }> {
  const res = await adminview.servers()
  const list = res.servers ?? []
  const servers: InstallServerRef[] = list.map((s) => ({
    id: s.id,
    name: s.name,
    hostname: s.hostname,
    status: s.status,
    organization_id: s.organization_id,
  }))
  const runtimes = (await Promise.all(
    list.map(async (s) => {
      const r = await api
        .get<{ runtimes: InstallationRuntime[] }>(`/v1/organizations/${s.organization_id}/servers/${s.id}/runtimes`)
        .catch(() => ({ runtimes: [] as InstallationRuntime[] }))
      return (r.runtimes ?? []).map((rt) => ({ ...rt, server_id: s.id }))
    }),
  )).flat()
  return { servers, runtimes }
}

async function loadJobs(): Promise<InstallJob[]> {
  const res = await api.get<{ jobs: InstallJob[] }>('/v1/jobs?limit=200')
  return (res.jobs ?? []).filter((j) => INSTALL_JOB_TYPES.has(j.type))
}

async function queueInstall(choice: InstallChoice, server: InstallServerRef | undefined): Promise<void> {
  const org = server?.organization_id
  if (!org) throw new Error('Server not found')
  if (choice.type === 'dbtools') {
    await api.post(`/v1/organizations/${org}/servers/${choice.serverId}/software/install`, {
      name: 'dbtools',
      version: 'latest',
    })
    return
  }
  await api.post(`/v1/organizations/${org}/servers/${choice.serverId}/runtimes`, {
    type: choice.type,
    version: choice.version,
  })
}

async function retryJob(job: InstallJob): Promise<void> {
  const res = await adminview.servers()
  const server = (res.servers ?? []).find((s) => s.id === job.server_id)
  if (!server) throw new Error('Server not found')
  if (job.type === 'install_database_tools') {
    await api.post(`/v1/organizations/${server.organization_id}/servers/${job.server_id}/software/install`, {
      name: 'dbtools',
      version: job.payload?.version ?? 'latest',
    })
    return
  }
  const type = job.payload?.type
  const version = job.payload?.version
  if (!type || !version) throw new Error('This job cannot be retried automatically')
  await api.post(`/v1/organizations/${server.organization_id}/servers/${job.server_id}/runtimes`, {
    type,
    version,
  })
}

const adapter: InstallationsAdapter = {
  loadJobs,
  loadFleet,
  queueInstall,
  retryJob,
}

export function AdminInstallationsProvider({ children }: { children: ReactNode }) {
  return (
    <InstallationsProvider adapter={adapter} catalog={ADMIN_INSTALL_CATALOG}>
      {children}
    </InstallationsProvider>
  )
}
