import { Injectable, inject, signal } from '@angular/core';
import { QueryClient, injectQuery } from '@tanstack/angular-query-experimental';
import { AuthService } from '../../core/auth/auth.service';
import { AdminApiService } from '../../core/services/admin-api.service';
import type { KycListResult, KycStatus } from '../../models/users.model';

export const KYC_PAGE_SIZE = 12;

/** Contrôleur du module KYC : file par statut, revue (bulk), URLs signées. */
@Injectable({ providedIn: 'root' })
export class KycService {
  private readonly api = inject(AdminApiService).client;
  private readonly auth = inject(AuthService);
  private readonly queryClient = inject(QueryClient);


  readonly status = signal<KycStatus>('pending');
  readonly query = signal('');
  readonly page = signal(0);

  readonly listQuery = injectQuery(() => ({
    queryKey: ['admin-kyc', this.status(), this.query(), this.page()],
    queryFn: () => this.fetchList(),
    enabled: this.auth.isAuthenticated(),
    staleTime: 10_000,
    placeholderData: (previous: KycListResult | undefined) => previous,
  }));

  setStatus(status: KycStatus): void {
    this.status.set(status);
    this.page.set(0);
  }

  async review(ids: string[], status: 'approved' | 'rejected', reason?: string): Promise<number> {
    const { data, error } = await this.api.rpc('admin_review_kyc', {
      p_ids: ids,
      p_status: status,
      p_reason: reason,
    });
    if (error) {
      throw new Error(error.message);
    }
    void this.queryClient.invalidateQueries({ queryKey: ['admin-kyc'] });
    void this.queryClient.invalidateQueries({ queryKey: ['admin-dashboard-stats'] });
    void this.queryClient.invalidateQueries({ queryKey: ['admin-users'] });
    return data ?? 0;
  }

  /** URL signée (1 h) d'un document du bucket privé kyc-documents. */
  async signedUrl(path: string): Promise<string | null> {
    return path ? '/api/kyc/'+encodeURIComponent(path) : null;
  }

  private async fetchList(): Promise<KycListResult> {
    const { data, error } = await this.api.rpc('admin_list_kyc', {
      p_status: this.status(),
      p_query: this.query() || undefined,
      p_limit: KYC_PAGE_SIZE,
      p_offset: this.page() * KYC_PAGE_SIZE,
    });
    if (error) {
      throw new Error(error.message);
    }
    return data as unknown as KycListResult;
  }
}
