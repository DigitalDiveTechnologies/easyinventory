"""Shared visual checks for the disposable local IIS fixtures only."""
from pathlib import Path


def theme_pair(page, name):
    control = page.get_by_role('combobox', name='Theme', exact=True)
    assert control.is_visible()
    for theme in ('light', 'dark'):
        control.press('Home' if theme == 'light' else 'End')
        assert control.input_value() == theme
        assert page.locator('html').get_attribute('data-theme') == theme
        ratios = control.evaluate("""select => {
            const rgb = s => s.match(/[0-9.]+/g).slice(0,3).map(Number);
            const luminance = s => rgb(s).map(n => n/255)
                .map(c => c <= 0.04045 ? c/12.92 : ((c+0.055)/1.055)**2.4)
                .reduce((a,x,i) => a+x*[.2126,.7152,.0722][i],0);
            const contrast = (fg,bg) => {
                let a=luminance(fg)+0.05, b=luminance(bg)+0.05;
                return Math.max(a,b)/Math.min(a,b);
            };
            let s=getComputedStyle(select), parent=getComputedStyle(select.parentNode);
            if (!select.matches(':focus-visible') || parseFloat(s.outlineWidth)<2) throw Error('Keyboard focus missing');
            return [contrast(s.color,s.backgroundColor),contrast(parent.color,parent.backgroundColor),
                    contrast(s.outlineColor,parent.backgroundColor)];
        }""")
        assert min(ratios[:2]) >= 4.5 and ratios[2] >= 3, ratios
        print(name, theme, 'selector, label, focus ratios', [round(n,2) for n in ratios])
        control.evaluate('el => el.blur()')
        for width in (1440,390):
            page.set_viewport_size(dict(width=width,height=900))
            page.wait_for_timeout(180)
            page.screenshot(path=str(Path('qa-screenshots') / f'{name}-{theme}-{width}.png'),
                            full_page=True, animations='disabled')
            assert page.evaluate('document.documentElement.scrollWidth <= innerWidth + 1'), (name,width)
        page.set_viewport_size(dict(width=1440,height=900))


def check_reload(page):
    control = page.locator('#inventory-theme')
    assert control.input_value() == 'light'
    control.select_option('dark')
    page.reload(wait_until='load',timeout=30000)
    assert control.input_value() == 'dark'
    control.select_option('light')
    page.reload(wait_until='load',timeout=30000)
    assert control.input_value() == 'light'
