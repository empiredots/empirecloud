<?php

namespace App\Console\Commands;

use App\Models\Setting;
use App\Services\ServerSettingsService;
use Illuminate\Console\Command;

class InstallDefaultsCommand extends Command
{
    /**
     * @var string
     */
    protected $signature = 'empirehost:install-defaults';

    /**
     * @var string
     */
    protected $description = 'Apply installer defaults (panel locale, etc.)';

    public function handle(): int
    {
        Setting::query()->updateOrCreate(
            ['key' => ServerSettingsService::DEFAULT_LOCALE],
            ['value' => 'en'],
        );

        return self::SUCCESS;
    }
}
