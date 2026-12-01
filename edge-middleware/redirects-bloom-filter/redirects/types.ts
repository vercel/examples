export interface RedirectEntry {
  destination: string
  permanent: boolean
}

export type RedirectEntries = Record<string, RedirectEntry>

export interface FilterStats {
  redirectCount: number
  errorRate: number
  filterBytes: number
  storeBytes: number
  sampleFalsePositive: string | null
}
