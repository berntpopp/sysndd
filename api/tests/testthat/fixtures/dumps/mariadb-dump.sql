/*M!999999\- enable the sandbox mode */ 
-- MariaDB dump 10.19  Distrib 10.11.14-MariaDB, for debian-linux-gnu (x86_64)
--
-- Host: 127.0.0.1    Database: sysndd_test
-- ------------------------------------------------------
-- Server version	8.4.8

/*!40101 SET @OLD_CHARACTER_SET_CLIENT=@@CHARACTER_SET_CLIENT */;
/*!40101 SET @OLD_CHARACTER_SET_RESULTS=@@CHARACTER_SET_RESULTS */;
/*!40101 SET @OLD_COLLATION_CONNECTION=@@COLLATION_CONNECTION */;
/*!40101 SET NAMES utf8mb4 */;
/*!40103 SET @OLD_TIME_ZONE=@@TIME_ZONE */;
/*!40103 SET TIME_ZONE='+00:00' */;
/*!40014 SET @OLD_UNIQUE_CHECKS=@@UNIQUE_CHECKS, UNIQUE_CHECKS=0 */;
/*!40014 SET @OLD_FOREIGN_KEY_CHECKS=@@FOREIGN_KEY_CHECKS, FOREIGN_KEY_CHECKS=0 */;
/*!40101 SET @OLD_SQL_MODE=@@SQL_MODE, SQL_MODE='NO_AUTO_VALUE_ON_ZERO' */;
/*!40111 SET @OLD_SQL_NOTES=@@SQL_NOTES, SQL_NOTES=0 */;

--
-- Table structure for table `zz_restore_generated`
--

DROP TABLE IF EXISTS `zz_restore_generated`;
/*!40101 SET @saved_cs_client     = @@character_set_client */;
/*!40101 SET character_set_client = utf8mb4 */;
CREATE TABLE `zz_restore_generated` (
  `id` int NOT NULL AUTO_INCREMENT,
  `state` enum('queued','GENERATED ALWAYS AS (','it''s') COLLATE utf8mb4_unicode_ci NOT NULL DEFAULT 'queued' COMMENT 'not GENERATED ALWAYS AS (1) STORED, a comment',
  `hash` char(8) COLLATE utf8mb4_unicode_ci NOT NULL,
  `note` text COLLATE utf8mb4_unicode_ci,
  `active_hash` char(8) COLLATE utf8mb4_unicode_ci GENERATED ALWAYS AS ((case when (`state` in (_utf8mb4'queued',_utf8mb4'a) STORED, b')) then `hash` else NULL end)) STORED,
  `hidden_key` varchar(32) COLLATE utf8mb4_unicode_ci GENERATED ALWAYS AS (concat(`hash`,_utf8mb4'-)')) STORED NOT NULL /*!80023 INVISIBLE */ COMMENT 'generated, too',
  PRIMARY KEY (`id`),
  UNIQUE KEY `uq_hidden` (`hidden_key`),
  UNIQUE KEY `uq_active` (`active_hash`),
  UNIQUE KEY `uq_expression` (((case when (`state` = _utf8mb4'queued') then `hash` else NULL end)))
) ENGINE=InnoDB AUTO_INCREMENT=4 DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
/*!40101 SET character_set_client = @saved_cs_client */;

--
-- Dumping data for table `zz_restore_generated`
--

LOCK TABLES `zz_restore_generated` WRITE;
/*!40000 ALTER TABLE `zz_restore_generated` DISABLE KEYS */;
INSERT INTO `zz_restore_generated` (`id`, `state`, `hash`, `note`, `active_hash`, `hidden_key`) VALUES (1,'queued','aaaa','CREATE TABLE `x` (\n  `c` int GENERATED ALWAYS AS (1) STORED,\n) \\ \' DEFINER=`a`@`b`','aaaa','aaaa-)'),
(2,'it\'s','bbbb',NULL,NULL,'bbbb-)'),
(3,'GENERATED ALWAYS AS (','cccc','grÃ¼n',NULL,'cccc-)');
/*!40000 ALTER TABLE `zz_restore_generated` ENABLE KEYS */;
UNLOCK TABLES;
/*!40103 SET TIME_ZONE=@OLD_TIME_ZONE */;

/*!40101 SET SQL_MODE=@OLD_SQL_MODE */;
/*!40014 SET FOREIGN_KEY_CHECKS=@OLD_FOREIGN_KEY_CHECKS */;
/*!40014 SET UNIQUE_CHECKS=@OLD_UNIQUE_CHECKS */;
/*!40101 SET CHARACTER_SET_CLIENT=@OLD_CHARACTER_SET_CLIENT */;
/*!40101 SET CHARACTER_SET_RESULTS=@OLD_CHARACTER_SET_RESULTS */;
/*!40101 SET COLLATION_CONNECTION=@OLD_COLLATION_CONNECTION */;
/*!40111 SET SQL_NOTES=@OLD_SQL_NOTES */;

-- Dump completed on 2026-12-22  9:06:32
