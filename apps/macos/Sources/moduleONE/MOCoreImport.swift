// MOCore widoczny w każdym pliku celu moduleONE bez osobnego `import MOCore`: pliki przeniesione w WP2-02
// z Sources/Ekranik/ bez zmian treści (main.swift, Pulpit/*) korzystają z logiki Pulpitu, która przeszła do MOCore.
// Pliki nowe i wydzielane od WP2-03 importują MOCore jawnie; ten plik można usunąć, gdy przeniesione pliki
// dostaną własny `import MOCore`.
@_exported import MOCore
