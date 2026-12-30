import {ChangeDetectionStrategy,Component,inject,signal} from '@angular/core';
import {Router} from '@angular/router';
import {AuthService} from '../../../core/auth/auth.service';
import {ToastService} from '../../../core/services/toast.service';
import {Logo} from '../../../shared/ui/logo/logo';
@Component({
 selector:'app-change-password',imports:[Logo],changeDetection:ChangeDetectionStrategy.OnPush,
 template:`
 <main class="flex min-h-dvh items-center justify-center px-4 py-8">
  <section class="glass-card w-full max-w-md p-6 sm:p-8">
   <app-logo [size]="44" />
   <h1 class="mt-4 font-display text-2xl font-extrabold">Mot de passe de service</h1>
   <p class="mt-2 text-sm text-ink-muted">{{auth.mustChangePassword()?'Choisissez votre propre mot de passe avant d’accéder au dashboard.':'Modifiez le mot de passe de votre compte administratif.'}}</p>
   <form class="mt-6 flex flex-col gap-4" (submit)="$event.preventDefault(); submit()">
    <label class="text-sm font-semibold">Mot de passe actuel<input type="password" autocomplete="current-password" class="input-glass mt-1" [value]="current()" (input)="current.set($any($event.target).value)" required /></label>
    <label class="text-sm font-semibold">Nouveau mot de passe<input type="password" autocomplete="new-password" class="input-glass mt-1" [value]="next()" (input)="next.set($any($event.target).value)" minlength="12" required /></label>
    <label class="text-sm font-semibold">Confirmer le mot de passe<input type="password" autocomplete="new-password" class="input-glass mt-1" [value]="confirm()" (input)="confirm.set($any($event.target).value)" required /></label>
    @if(error()){<p role="alert" class="text-sm text-danger">{{error()}}</p>}
    <button class="btn-brand w-full" type="submit" [disabled]="busy() || next().length<12 || next()!==confirm() || !current()">{{busy()?'Modification…':'Enregistrer et se reconnecter'}}</button>
   </form>
   <button class="mt-4 w-full text-center text-sm font-semibold text-brand-600" type="button" (click)="back()">{{auth.mustChangePassword()?'Se déconnecter':'Retour au dashboard'}}</button>
  </section>
 </main>`
})
export class ChangePassword {
 protected readonly auth=inject(AuthService); private readonly router=inject(Router);private readonly toast=inject(ToastService);
 protected readonly current=signal('');protected readonly next=signal('');protected readonly confirm=signal('');protected readonly busy=signal(false);protected readonly error=signal('');
 protected async submit(){if(this.busy()||this.next().length<12||this.next()!==this.confirm()||!this.current())return;this.busy.set(true);this.error.set('');try{await this.auth.changePassword(this.current(),this.next());this.current.set('');this.next.set('');this.confirm.set('');this.toast.success('Mot de passe modifié. Reconnectez-vous.');}catch(e){this.error.set(e instanceof Error?e.message:'Modification impossible.');}finally{this.busy.set(false);}}
 protected back(){if(this.auth.mustChangePassword())void this.auth.signOut();else void this.router.navigateByUrl('/');}
}
