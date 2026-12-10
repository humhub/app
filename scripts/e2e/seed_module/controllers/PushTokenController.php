<?php

namespace humhub\modules\e2e\controllers;

use humhub\modules\fcmPush\models\FcmUser;
use Yii;
use yii\web\Controller;
use yii\web\Response;

/**
 * Lets the e2e tests on the device check fcm-push's token store.
 *
 * A plain Yii controller, so it answers without a HumHub session: the test
 * also checks after the app has logged out. Only exists in the disposable
 * test backend.
 */
class PushTokenController extends Controller
{
    public function actionIndex(string $token)
    {
        Yii::$app->response->format = Response::FORMAT_JSON;

        return ['registered' => FcmUser::find()->where(['token' => $token])->exists()];
    }
}
