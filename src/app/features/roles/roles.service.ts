import { Injectable, inject } from '@angular/core';
import { QueryClient, injectQuery } from '@tanstack/angular-query-experimental';
import { AuthService } from '../../core/auth/auth.service';
import { AdminApiService } from '../../core/services/admin-api.service';
import type { AdminRole } from '../../models/admin.model';

export interface AdminMember {
  user_id: string;
  role: AdminRole;
  display_name: string | null;
  is_active: boolean;
  created_at: string;
  email: string | null;
  last_sign_in_at: string | null;
  must_change_password: boolean;
  revoked: boolean;
}

/** Sprint A10 — gestion des accès back-office (super admin). */
@Injectable({ providedIn: 'root' })
export class RolesService {
  private readonly api = inject(AdminApiService).client;
  private readonly auth = inject(AuthService);
  private readonly queryClient = inject(QueryClient);

  readonly adminsQuery = injectQuery(() => ({
    queryKey: ['admin-admins'],
    queryFn: () => this.fetchAdmins(),
    enabled: this.auth.isAuthenticated(),
    staleTime: 15_000,
  }));

  async grant(email: string, role: AdminRole, displayName: string, password: string): Promise<void> {
    const { error } = await this.api.request('staff/create', {email,role,displayName,password});
    if (error) throw new Error(error.message);
    this.invalidate();
  }

  async resetPassword(id: string, password: string): Promise<void> {
    const {error}=await this.api.request('staff/reset-password',{id,password});
    if(error) throw new Error(error.message);
    this.invalidate();
  }

  async setActive(userId: string, active: boolean): Promise<void> {
    const { error } = await this.api.rpc('admin_set_admin_active', {
      p_user_id: userId,
      p_active: active,
    });
    if (error) {
      throw new Error(error.message);
    }
    this.invalidate();
  }

  async revoke(userId: string): Promise<void> {
    const { error } = await this.api.rpc('admin_revoke_role', { p_user_id: userId });
    if (error) {
      throw new Error(error.message);
    }
    this.invalidate();
  }

  private invalidate(): void {
    void this.queryClient.invalidateQueries({ queryKey: ['admin-admins'] });
  }

  private async fetchAdmins(): Promise<AdminMember[]> {
    const { data, error } = await this.api.rpc('admin_list_admins');
    if (error) {
      throw new Error(error.message);
    }
    return (data ?? []) as unknown as AdminMember[];
  }
}
