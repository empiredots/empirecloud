import { usePage } from '@inertiajs/react';
import { useAppearance } from '@/hooks/use-appearance';
import { EMPIREHOST_LOG_ICON, EMPIREHOST_LOGO } from '@/lib/empirehost-assets';
import { cn } from '@/lib/utils';

function useEmpireHostLogoUrl(): string {
    const { resolvedAppearance } = useAppearance();

    return EMPIREHOST_LOGO[resolvedAppearance];
}

function DefaultLogoImage({
    className,
    size = 'md',
}: {
    className?: string;
    size?: 'md' | 'lg';
}) {
    const src = useEmpireHostLogoUrl();
    const height = size === 'lg' ? 'h-14' : 'h-10';
    const maxWidth = size === 'lg' ? 'max-w-[14rem]' : 'max-w-[12rem]';

    return (
        <img
            src={src}
            alt=""
            aria-hidden="true"
            className={cn(
                'w-auto object-contain object-left select-none',
                maxWidth,
                height,
                className,
            )}
            draggable={false}
        />
    );
}

function DefaultLogoMark({ className }: { className?: string }) {
    return (
        <img
            src={EMPIREHOST_LOG_ICON}
            alt=""
            aria-hidden="true"
            className={cn('object-contain select-none', className)}
            draggable={false}
        />
    );
}

/**
 * The default panel logo, or a reseller's own logo and name.
 */
export default function AppLogo({
    className,
    showWordmark = true,
    size = 'md',
}: {
    className?: string;
    showWordmark?: boolean;
    size?: 'md' | 'lg';
}) {
    const { branding, name: appName } = usePage().props;

    if (!branding) {
        return (
            <span className={cn('flex items-center', className)}>
                <DefaultLogoImage size={size} />
            </span>
        );
    }

    return (
        <span className={cn('flex items-center gap-2.5', className)}>
            <AppLogoMark
                className={
                    size === 'lg' ? 'size-14 shrink-0' : 'size-10 shrink-0'
                }
            />
            {showWordmark &&
                (branding.name ? (
                    <span
                        className={cn(
                            'truncate font-extrabold tracking-tight',
                            size === 'lg' ? 'text-2xl' : 'text-lg',
                        )}
                    >
                        {branding.name}
                    </span>
                ) : (
                    <DefaultWordmark
                        appName={appName}
                        size={size}
                        className="truncate"
                    />
                ))}
        </span>
    );
}

function DefaultWordmark({
    appName,
    size,
    className,
}: {
    appName: string;
    size: 'md' | 'lg';
    className?: string;
}) {
    const textClass =
        size === 'lg'
            ? 'text-3xl font-black tracking-tight'
            : 'text-[22px] font-black tracking-tight';

    const hostMatch = appName.match(/^(.*)(host)$/i);
    if (hostMatch) {
        return (
            <span className={cn(textClass, className)}>
                {hostMatch[1]}
                <span className="empirehost-logo-gradient bg-clip-text text-transparent">
                    {hostMatch[2]}
                </span>
            </span>
        );
    }

    return <span className={cn(textClass, className)}>{appName}</span>;
}

/**
 * The panel logo mark, or a reseller's logo; a reseller without one gets the
 * first letter of its name on its colour.
 */
export function AppLogoMark({ className }: { className?: string }) {
    const { branding } = usePage().props;

    if (branding?.logo_url) {
        return (
            <img
                src={branding.logo_url}
                alt=""
                aria-hidden="true"
                className={cn('object-contain select-none', className)}
                draggable={false}
            />
        );
    }

    if (branding) {
        return (
            <span
                aria-hidden="true"
                className={cn(
                    'flex items-center justify-center rounded-xl bg-primary font-extrabold text-primary-foreground select-none',
                    className,
                )}
            >
                {(branding.name ?? '?').slice(0, 1).toUpperCase()}
            </span>
        );
    }

    return <DefaultLogoMark className={className} />;
}
