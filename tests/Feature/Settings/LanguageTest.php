<?php

namespace Tests\Feature\Settings;

use App\Models\LoginKey;
use App\Models\User;
use App\Services\ServerSettingsService;
use Illuminate\Auth\Notifications\ResetPassword;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Notification;
use Inertia\Testing\AssertableInertia as Assert;
use Tests\TestCase;

class LanguageTest extends TestCase
{
    use RefreshDatabase;

    private const KEY = 'rxk_budi56789abcdefghijABCDEFGHIJ0123456789';

    public function test_the_sign_in_page_is_shown_in_english()
    {
        $this->get(route('login'))
            ->assertOk()
            ->assertInertia(fn (Assert $page) => $page->where('locale', 'en'));
    }

    public function test_validation_messages_are_in_english()
    {
        $user = User::factory()->create(['name' => 'Budi']);

        $this->actingAs($user)
            ->withSession(['auth.password_confirmed_at' => time()])
            ->patch(route('profile.update'), ['name' => '', 'email' => $user->email])
            ->assertSessionHasErrors(['name' => 'The name field is required.']);

        $this->assertSame('Budi', $user->fresh()->name);
    }

    public function test_the_api_answers_in_english()
    {
        $account = User::factory()->create();
        LoginKey::factory()->for($account)->withSecret(self::KEY)->create(['permissions' => ['domains:write']]);

        $this->withToken(self::KEY)
            ->postJson('/api/v1/domains', ['domain' => ''])
            ->assertUnprocessable()
            ->assertJsonValidationErrors(['domain' => 'The domain field is required.']);
    }

    public function test_a_password_reset_email_is_in_english()
    {
        Notification::fake();
        $user = User::factory()->create();

        $this->post(route('password.email'), ['email' => $user->email]);

        Notification::assertSentTo($user, ResetPassword::class, fn ($notification, $channels, $notifiable, ?string $locale): bool => $locale === 'en');
    }

    public function test_the_panel_default_language_is_english_when_not_configured()
    {
        config(['app.locale' => 'en']);

        $this->assertSame('en', app(ServerSettingsService::class)->defaultLocale());
    }
}
