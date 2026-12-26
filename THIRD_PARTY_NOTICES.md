# Third-Party Notices

R-Flashcards is released under the [MIT License](LICENSE). It depends on the following third-party component.

| Component | Version | License | Used for |
|---|---|---|---|
| [swift-fsrs](https://github.com/open-spaced-repetition/swift-fsrs) | commit `4fbaf20184d62f82a9f44f343337c61a2c5483e9` | MIT | FSRS-6 review scheduling |

swift-fsrs is not included in this repository. Swift Package Manager downloads it at build time and it is linked into the built app. It declares no package dependencies of its own at this commit.

The app also uses frameworks and dictionaries that ship with macOS and iOS. The system dictionaries are the property of their publishers; no dictionary content is included in this repository, and the dictionary-style text in the tests is made up.

The app icon was made for this project.

## swift-fsrs

```
MIT License

Copyright (c) 2023 Ben Smiley

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```
