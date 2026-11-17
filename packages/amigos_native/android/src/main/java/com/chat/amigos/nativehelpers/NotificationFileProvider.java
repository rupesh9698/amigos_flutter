package com.chat.amigos.nativehelpers;

import androidx.core.content.FileProvider;

/** Its own class, so it never clashes with other plugins' FileProviders. */
public class NotificationFileProvider extends FileProvider {}
