<?php

namespace Tests\Feature\Console;

use App\Models\Setting;
use App\Services\ServerSettingsService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

class InstallDefaultsCommandTest extends TestCase
{
    use RefreshDatabase;

    public function test_it_sets_the_default_panel_locale_to_english(): void
    {
        $this->artisan('empirehost:install-defaults')
            ->assertSuccessful();

        $setting = Setting::query()->where('key', ServerSettingsService::DEFAULT_LOCALE)->sole();

        $this->assertSame('en', $setting->value);
    }
}
