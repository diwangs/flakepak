#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Print a greeting in the language of LANG. Like gettext, find it through the
 * link the app keeps for each locale into its Locale extension, and fall back
 * to English when the extension does not provide that language. */
int main(void)
{
    const char *locale = getenv("LANG");
    size_t length = locale ? strcspn(locale, "@_.") : 0;
    char path[256];
    char text[256];

    if (length > 0 && length < 64) {
        snprintf(path, sizeof(path), "/app/share/locale/%.*s/LC_MESSAGES/greeting",
                 (int) length, locale);
        FILE *file = fopen(path, "r");
        if (file) {
            int found = fgets(text, sizeof(text), file) != NULL;
            fclose(file);
            if (!found)
                return 1;
            fputs(text, stdout);
            return 0;
        }
    }
    puts("Hello");
    return 0;
}
