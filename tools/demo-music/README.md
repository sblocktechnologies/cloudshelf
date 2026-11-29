# Demo music library

Six Chopin albums for the README shots and demo video: CC0 recordings from Musopen's
[Complete Works of Frédéric Chopin](https://archive.org/details/musopen-chopin-complete-works-flac)
(the MP3 files), with album covers made from public-domain paintings on Wikimedia Commons.

| Album | Cover painting |
|---|---|
| Nocturnes | Vincent van Gogh, *The Starry Night* (1889) |
| Waltzes | Pierre-Auguste Renoir, *Bal du moulin de la Galette* (1876) |
| Études | Katsushika Hokusai, *The Great Wave off Kanagawa* (c. 1831) |
| The Four Ballades | Caspar David Friedrich, *Wanderer above the Sea of Fog* (1818) |
| Preludes | Claude Monet, *Impression, Sunrise* (1872) |
| Polonaises | J. M. W. Turner, *The Fighting Temeraire* (1839) |

`paintings.txt` has each painting's Commons file. `tracks.txt` lists the album and Musopen file name of each track. Musopen's own title tags
name the wrong piece on several files, so titles come from the file names. `covers.py`
makes a 1400 px square cover from each painting (`paint/<Album>.jpg`): the painting
full-bleed, with "CHOPIN" and the album title in large white type at the top left, so
the text stays readable at thumbnail size.

Folder layout the server reads: `music/Frédéric Chopin/<Album>/NN Title.mp3` plus `cover.jpg`.
