<?php

namespace App\Enums;

/** The language the panel is shown in (English only). */
enum Locale: string
{
    case English = 'en';

    public function label(): string
    {
        return 'English';
    }
}
