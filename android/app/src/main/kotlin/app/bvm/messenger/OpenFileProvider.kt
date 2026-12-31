package app.bvm.messenger

import androidx.core.content.FileProvider

/** Own subclass, so it never clashes with a plugin's FileProvider entry. */
class OpenFileProvider : FileProvider()
