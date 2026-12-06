import { Head } from '@inertiajs/react';
import { Palette } from 'lucide-react';
import AppearanceTabs from '@/components/appearance-tabs';
import SettingsCard from '@/components/settings-card';
import { t, tk } from '@/lib/i18n';
import { edit as editAppearance } from '@/routes/appearance';

export default function Appearance() {
    return (
        <>
            <Head title={t('Appearance settings')} />

            <SettingsCard
                icon={Palette}
                title={t('Appearance')}
                description={t(
                    "Choose a light or dark theme, or follow your device's setting.",
                )}
            >
                <AppearanceTabs />
            </SettingsCard>
        </>
    );
}

Appearance.layout = {
    breadcrumbs: [
        {
            title: tk('Appearance settings'),
            href: editAppearance(),
        },
    ],
};
