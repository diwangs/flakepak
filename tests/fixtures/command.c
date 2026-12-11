#include <stdio.h>
#include <stdlib.h>

static int probe_file(const char *path)
{
    if (!path)
        return 1;
    FILE *file = fopen(path, "r");
    if (!file)
        return 2;
    char text[256];
    if (!fgets(text, sizeof(text), file)) {
        fclose(file);
        return 3;
    }
    fclose(file);
    file = fopen(path, "a");
    if (file) {
        fclose(file);
        return 4;
    }
    fputs(text, stdout);
    return 0;
}

int main(int argc, char **argv)
{
    if (argc > 1)
        return probe_file(argc > 2 ? argv[2] : getenv("FIXTURE_FILE"));

    const char *data = getenv("XDG_DATA_HOME");
    char path[4096];

    if (!data || snprintf(path, sizeof(path), "%s/flakepak-test", data) >= sizeof(path))
        return 1;

    FILE *file = fopen(path, "w");
    if (!file)
        return 2;

    fputs("flakepak fixture launched\n", file);
    return fclose(file) != 0;
}
