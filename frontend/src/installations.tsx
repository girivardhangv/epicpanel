import { useMemo } from 'react'
import type { ReactNode } from 'react'
import { api } from '@/lib/api'
import { useAuth } from '@/context/AuthContext'
import { InstallationsProvider } from '@epicpanel/ui'
import type {
  InstallChoice, InstallJob, InstallServerRef, InstallationRuntime, InstallationsAdapter,
} from '@epicpanel/ui'
import type { Server } from '@/lib/types'

export const PLATFORM_INSTALL_CATALOG = [
  { type: 'php', label: 'PHP', versions: ['8.1', '8.2', '8.3', '8.4', '8.5'], defaultVersion: '8.3' },
  { type: 'node', label: 'Node.js', versions: ['20', '21', '22', '23', '24'], defaultVersion: '22' },
  { type: 'python', label: 'Python', versions: ['latest'], defaultVersion: 'latest' },
  { type: 'go', label: 'Go', versions: ['1.24', '1.26'], defaultVersion: '1.24' },
  { type: 'apache', label: 'Apache', versions: ['2.4'], defaultVersion: '2.4' },
  { type: 'openlitespeed', label: 'OpenLiteSpeed', versions: ['1.8'], defaultVersion: '1.8' },
  { type: 'java', label: 'Java', versions: ['21', '25'], defaultVersion: '21' },
  { type: 'redis', label: 'Redis', versions: ['latest'], defaultVersion: 'latest' },
]

const INSTALL_JOB_TYPES = new Set([
  'install_runtime', 'remove_runtime', 'install_database_tools',
  'install_extension', 'remove_extension',
])

interface PlatformServer extends Server {
  organization_id: string
}

function makeAdapter(orgId: string | undefined): InstallationsAdapter {
  let knownServers: PlatformServer[] = []

  const loadServers = async (): Promise<PlatformServer[]> => {
    if (!orgId) return []
    const res = await api.get<{ servers: PlatformServer[] }>(`/v1/organizations/${orgId}/servers`)
    knownServers = res.servers ?? []
    return knownServers
  }

  const serverIDs = () => new Set(knownServers.map((s) => s.id))

  return {
    async loadJobs(): Promise<InstallJob[]> {
      if (!orgId) return []
      if (knownServers.length === 0) await loadServers().catch(() => [])
      const ids = serverIDs()
      const res = await api.get<{ jobs: InstallJob[] }>('/v1/jobs?limit=200')
      return (res.jobs ?? []).filter((j) => ids.has(j.server_id) && INSTALL_JOB_TYPES.has(j.type))
    },

    async loadFleet(): Promise<{ servers: InstallServerRef[]; runtimes: InstallationRuntime[] }> {
      const list = await loadServers()
      const servers: InstallServerRef[] = list.map((s) => ({
        id: s.id,
        name: s.name,
        hostname: s.hostname,
        status: s.status,
        organization_id: s.organization_id,
      }))
      if (!orgId) return { servers, runtimes: [] }
      const runtimes = (await Promise.all(
        list.map(async (s) => {
          const res = await api
            .get<{ runtimes: InstallationRuntime[] }>(`/v1/organizations/${orgId}/servers/${s.id}/runtimes`)
            .catch(() => ({ runtimes: [] as InstallationRuntime[] }))
          return (res.runtimes ?? []).map((r) => ({ ...r, server_id: s.id }))
        }),
      )).flat()
      return { servers, runtimes }
    },

    async queueInstall(choice: InstallChoice): Promise<void> {
      if (!orgId) throw new Error('No organization selected')
      if (choice.type === 'dbtools') {
        await api.post(`/v1/organizations/${orgId}/servers/${choice.serverId}/software/install`, {
          name: 'dbtools', version: 'latest',
        })
        return
      }
      await api.post(`/v1/organizations/${orgId}/servers/${choice.serverId}/runtimes`, {
        type: choice.type,
        version: choice.version,
      })
    },

    async retryJob(job: InstallJob): Promise<void> {
      if (!orgId) throw new Error('No organization selected')
      if (job.type === 'install_database_tools') {
        await api.post(`/v1/organizations/${orgId}/servers/${job.server_id}/software/install`, {
          name: 'dbtools', version: job.payload?.version ?? 'latest',
        })
        return
      }
      const type = job.payload?.type
      const version = job.payload?.version
      if (!type || !version) throw new Error('This job cannot be retried automatically')
      await api.post(`/v1/organizations/${orgId}/servers/${job.server_id}/runtimes`, { type, version })
    },
  }
}

export function PlatformInstallationsProvider({ children }: { children: ReactNode }) {
  const { user, org } = useAuth()
  const adapter = useMemo(() => makeAdapter(org?.id), [org?.id])
  const enabled = !!org && !!user?.is_platform_admin
  return (
    <InstallationsProvider adapter={adapter} catalog={PLATFORM_INSTALL_CATALOG} enabled={enabled}>
      {children}
    </InstallationsProvider>
  )
}
